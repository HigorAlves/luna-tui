// The configured Jira sites (RFC 0015): one per credential, each with its own client, identity, expiry, backoff and error, so
// one that fails never ends the work of another. The credentials are read on every use, so a new secret, a new site or a
// deleted one takes effect without a restart: what went on with the old one ends, and its client refuses every call before it is
// made. A write names its site; only when exactly one is configured is it implied.
import type { JiraLink, JiraProblemCode, JiraSiteStatus, TaskSource } from "@hardness/contracts";

import { siteName, siteOfLink, siteOfSource, siteUrl } from "@hardness/domain/shared";
import { Fence, FencedError, type Pass } from "@application/ops/fence.ts";
import { joinedPass } from "./joined-pass.ts";
import { type Jira, JiraAuthError, JiraError, JiraForbiddenError, type JiraMe, JiraRateLimitError, NoJiraTokenError, SiteRequiredError, UnknownSiteError, jiraWhy } from "./jira.ts";

/** A Jira credential as the store holds it. The secret goes to `connect` and nowhere else. */
export interface JiraCredential {
  id: string;
  /** The site's address, as entered. */
  site: string;
  email: string;
  token: string;
  cloudId: string | null;
  tokenExpiresAt: string | null;
}

/** The credential store, as much of it as Jira needs: the `jira` credentials with a secret, in the order they were made. */
export interface JiraCredentials {
  list(): readonly JiraCredential[];
}

export type JiraIdentity = { accountId: string; displayName: string; timeZone: string | null };

export interface JiraSitesOptions {
  credentials: JiraCredentials;
  connect(credential: JiraCredential): Jira;
  now?: () => Date;
  /** A site's identity, error or backoff changed (`jira.changed`). */
  onChanged?(site: string): void;
  /** What a call said about a credential, for the store: whose it is, or why it cannot be used. */
  noted?(credentialId: string, what: { identity: JiraIdentity & { site: string } } | { problem: { code: JiraProblemCode; message: string } | null }): void;
}

/** How long the loops leave a site alone after it refused the token; a new secret ends it. */
export const REFUSED_BACKOFF_MS = 15 * 60_000;
/** How long a rate limit holds when Jira did not say, and the longest it may. */
export const LIMIT_BACKOFF_MS = 5 * 60_000;
export const MAX_LIMIT_BACKOFF_MS = 60 * 60_000;

/** When a site's token expires: what was entered, overridden by the date a 401 names once it has gone. */
export class TokenExpiry {
  at: string | null;

  constructor(configured: string | null = null) {
    this.at = configured;
  }

  /** Notes the expiry from an auth error, when it carries one. */
  note(error: unknown): void {
    if (error instanceof JiraAuthError && error.expiresAt) this.at = error.expiresAt;
  }
}

export class JiraSite {
  readonly site: string;
  readonly url: string;
  readonly expiry: TokenExpiry;
  /** The client. Each call says how the site is: a refusal, a limit and an answer are kept here. */
  readonly jira: Jira;
  polledAt: Date | null = null;
  me: JiraMe | null = null;
  problem: { code: JiraProblemCode; message: string } | null = null;
  private asking: Promise<JiraMe> | null = null;
  private until: { at: Date; limited: boolean } | null = null;
  private readonly fence = new Fence();

  constructor(
    readonly credentialId: string,
    site: string,
    client: Jira,
    tokenExpiresAt: string | null,
    private readonly deps: { now: () => Date; changed: () => void; noted: JiraSitesOptions["noted"]; /** Whether this is still the site in use. */ current: () => boolean },
  ) {
    this.site = site;
    this.url = siteUrl(site);
    this.expiry = new TokenExpiry(tokenExpiresAt);
    this.jira = this.watched(client);
  }

  /** A pass over this site: it ends when its credential changes or goes, or when `holds` (the loop's own reasons) says so. */
  pass(passes: readonly Pass[] = [], holds: () => boolean = () => true): Pass {
    return joinedPass([this.fence.pass(), ...passes], () => holds() && this.deps.current());
  }

  /** The credential changed or went: every pass so far has ended. */
  retire(): void {
    this.fence.renew();
  }

  /** Whether a loop may ask the site now: not inside a rate limit, nor just refused. */
  ready(): boolean {
    return this.until === null || this.deps.now() >= this.until.at;
  }

  get backoffUntil(): Date | null {
    return this.ready() ? null : this.until!.at;
  }

  /** Who the credential is, asked once. */
  async identity(): Promise<JiraMe> {
    if (this.me) return this.me;
    this.asking ??= this.jira.me().finally(() => {
      this.asking = null;
    });
    return this.asking;
  }

  /** A pass over the site ended. */
  polled(): void {
    this.polledAt = this.deps.now();
  }

  status(): JiraSiteStatus {
    return {
      site: this.site,
      url: this.url,
      credential: this.credentialId,
      identity: this.me ? { accountId: this.me.accountId, displayName: this.me.displayName, timeZone: this.me.timeZone } : null,
      tokenExpiresAt: this.expiry.at,
      polledAt: this.polledAt?.toISOString() ?? null,
      error: this.problem?.message ?? null,
      problem: this.problem,
      backoffUntil: this.backoffUntil?.toISOString() ?? null,
    };
  }

  /** The client with every call watched; a call inside a rate limit, or with a credential that is not in use any more, is refused without asking. */
  private watched(client: Jira): Jira {
    const calls = client as unknown as Record<string, (...args: unknown[]) => Promise<unknown>>;
    return new Proxy(client, {
      get: (target, name) => {
        const call = Reflect.get(target, name);
        if (typeof call !== "function" || typeof name !== "string") return call;
        return async (...args: unknown[]) => {
          if (!this.deps.current()) throw new FencedError();
          if (this.until?.limited && !this.ready()) throw new JiraRateLimitError(`${this.site} asked to wait until ${this.until.at.toISOString()}`, this.until.at.getTime() - this.deps.now().getTime());
          try {
            const answer = await calls[name]!(...args);
            // What an old secret is told says nothing about the one that came after it.
            if (!this.deps.current()) return answer;
            this.answered();
            if (name === "me") this.known(answer as JiraMe);
            return answer;
          } catch (error) {
            if (this.deps.current()) this.failed(error, name);
            throw error;
          }
        };
      },
    });
  }

  private known(me: JiraMe): void {
    const news = this.me?.accountId !== me.accountId;
    this.me = me;
    if (!news) return;
    this.deps.noted?.(this.credentialId, { identity: { site: this.site, accountId: me.accountId, displayName: me.displayName, timeZone: me.timeZone } });
    this.deps.changed();
  }

  /** The site answered: whatever kept it from being used is over. A rate limit is not: a call sent before it may answer after it. */
  private answered(): void {
    if (this.until?.limited && !this.ready()) return;
    this.until = null;
    this.set(null);
  }

  private failed(error: unknown, call: string): void {
    const now = this.deps.now().getTime();
    if (error instanceof JiraAuthError) {
      this.expiry.note(error);
      const expired = this.expiry.at !== null && Date.parse(this.expiry.at) <= now;
      this.until = { at: new Date(now + REFUSED_BACKOFF_MS), limited: false };
      return this.set({ code: expired ? "expired" : "unauthorized", message: expired ? `the token of ${this.site} has expired` : `${this.site} refused the token` });
    }
    if (error instanceof JiraRateLimitError) {
      this.until = { at: new Date(now + Math.min(error.retryAfterMs ?? LIMIT_BACKOFF_MS, MAX_LIMIT_BACKOFF_MS)), limited: true };
      return this.set({ code: "rate_limited", message: `${this.site} limits the rate of calls` });
    }
    if (error instanceof JiraForbiddenError) {
      // About one issue it is that issue's answer; about the account itself it is the credential's.
      if (call === "me") this.set({ code: "missing_scope", message: `the token of ${this.site} may not read its own account` });
      return;
    }
    if (error instanceof JiraError && error.status !== null && error.status < 500) return this.answered();
    this.set({ code: "unreachable", message: `${this.site}: ${jiraWhy(error)}` });
  }

  private set(problem: JiraSite["problem"]): void {
    if (this.problem?.code === problem?.code) return;
    this.problem = problem;
    this.deps.noted?.(this.credentialId, { problem });
    this.deps.changed();
  }
}

export class JiraSites {
  private held: Array<{ credential: JiraCredential; site: JiraSite }> = [];
  private taken: JiraSiteStatus[] = [];
  private readonly now: () => Date;

  constructor(private readonly options: JiraSitesOptions) {
    this.now = options.now ?? (() => new Date());
  }

  /** Every usable site, in the credentials' order. */
  list(): JiraSite[] {
    this.refresh();
    return this.held.map((h) => h.site);
  }

  /** The site by its name or address; null when no credential is for it. */
  find(site: string | null | undefined): JiraSite | null {
    const name = siteName(site);
    return name ? (this.list().find((s) => s.site === name) ?? null) : null;
  }

  /** The site a call is for: the one it names, else the only one. A named site is never replaced by another. */
  resolve(site?: string | null): JiraSite {
    const sites = this.list();
    if (site !== undefined && site !== null) {
      const found = this.find(site);
      if (!found) throw sites.length === 0 ? new NoJiraTokenError() : new UnknownSiteError(site);
      return found;
    }
    if (sites.length === 0) throw new NoJiraTokenError();
    if (sites.length > 1) throw new SiteRequiredError(sites.map((s) => s.site));
    return sites[0]!;
  }

  /** The site of a ticket's link: its own, else (a link that names none) the only one. Null when it is not configured. */
  forLink(link: Pick<JiraLink, "url"> & { site?: string | null }): JiraSite | null {
    return this.named(siteOfLink(link));
  }

  forSource(source: TaskSource): JiraSite | null {
    return source.kind === "jira" ? this.named(siteOfSource(source)) : null;
  }

  /** Whether a loop's site is still the one in use: false once its secret changed or its credential went. */
  current(site: JiraSite): boolean {
    return this.list().includes(site);
  }

  /** Every configured site's state, a credential on a site that another one already has included. */
  statuses(): JiraSiteStatus[] {
    const sites = this.list();
    return [...sites.map((s) => s.status()), ...this.taken];
  }

  private named(name: string | null): JiraSite | null {
    const sites = this.list();
    return name ? (sites.find((s) => s.site === name) ?? null) : sites.length === 1 ? sites[0]! : null;
  }

  private refresh(): void {
    const next: typeof this.held = [];
    const taken: JiraSiteStatus[] = [];
    for (const credential of this.options.credentials.list()) {
      const name = siteName(credential.site);
      if (!name) continue;
      const holder = next.find((h) => h.site.site === name);
      if (holder) {
        const message = `${name} already has another credential`;
        taken.push({ site: name, url: siteUrl(name), credential: credential.id, identity: null, tokenExpiresAt: credential.tokenExpiresAt, polledAt: null, error: message, problem: { code: "identity_taken", message }, backoffUntil: null });
        continue;
      }
      const same = this.held.find((h) => sameCredential(h.credential, credential));
      next.push(same ?? { credential, site: this.open(credential, name) });
    }
    const gone = this.held.filter((h) => !next.includes(h));
    this.held = next;
    this.taken = taken;
    for (const { site } of gone) site.retire();
  }

  private open(credential: JiraCredential, name: string): JiraSite {
    const site: JiraSite = new JiraSite(credential.id, name, this.options.connect(credential), credential.tokenExpiresAt, {
      now: this.now,
      current: () => this.current(site),
      changed: () => this.options.onChanged?.(name),
      noted: this.options.noted,
    });
    return site;
  }
}

const sameCredential = (a: JiraCredential, b: JiraCredential): boolean =>
  a.id === b.id && siteName(a.site) === siteName(b.site) && a.email === b.email && a.token === b.token && a.cloudId === b.cloudId && a.tokenExpiresAt === b.tokenExpiresAt;

/** One client as one site, for a machine configured from its environment and for tests. */
export function oneSite(site: string | null, client: Jira, expiresAt: string | null = null, now?: () => Date): JiraSites {
  const list: JiraCredential[] = site ? [{ id: "env-jira", site, email: "", token: "", cloudId: null, tokenExpiresAt: expiresAt }] : [];
  return new JiraSites({ credentials: { list: () => list }, connect: () => client, ...(now ? { now } : {}) });
}
