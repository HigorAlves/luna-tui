// Which GitHub account a call goes to: the one picked for the repository, else its owner's default, else the only account there is. Pure.
// A choice is never replaced by a guess: a pick whose account is gone refuses, it does not fall through to the next rule.

/** The only host the machine works with; names carry it so that another one needs no new field. */
export const GITHUB_HOST = "github.com";

/** The accounts chosen: by `host/owner` and by `host/owner/name`, lower case. */
export interface Picks {
  owners: Readonly<Record<string, string>>;
  repos: Readonly<Record<string, string>>;
}
export const NO_PICKS: Picks = { owners: {}, repos: {} };

export type Route = { ok: true; account: string } | { ok: false; why: string };

export const ownerKey = (host: string, owner: string): string => `${host}/${owner}`.toLowerCase();
export const repoKey = (host: string, owner: string, name: string): string => `${host}/${owner}/${name}`.toLowerCase();

const SEGMENT = /^[\w.-]+$/;
const isName = (s: string): boolean => SEGMENT.test(s) && s !== "." && s !== "..";

/** `host/owner/name` as the wire carries a repository; null for anything else. */
export function parseRepo(repo: string): { host: string; owner: string; name: string; slug: string } | null {
  const parts = repo.split("/");
  const [host = "", owner = "", name = ""] = parts;
  if (parts.length !== 3 || !/^[a-z0-9.-]+\.[a-z0-9-]+$/i.test(host) || !isName(owner) || !isName(name)) return null;
  return { host: host.toLowerCase(), owner, name, slug: `${owner}/${name}` };
}

/** The account for `target`: an `owner/name`, or an owner alone for a call about the organisation. `accounts` are the ids of github.com's. */
/** `suspended`: accounts whose secret was replaced and whose new user GitHub has not confirmed yet. A pick of one answers for nothing meanwhile: the new
 *  token may be somebody else's, and the repositories were chosen for the user before. */
export function routeOf(target: string, accounts: readonly string[], picks: Picks, suspended: ReadonlySet<string> = new Set()): Route {
  if (accounts.length === 0) return { ok: false, why: "no GitHub account is connected" };
  const [owner = "", name] = target.split("/");
  const chosen = (of: Readonly<Record<string, string>>, key: string): string | undefined => (Object.hasOwn(of, key) ? of[key] : undefined);
  const gone = (what: string): Route => ({ ok: false, why: `the account chosen for ${what} is not connected any more: choose another one` });
  const held = (what: string, account: string): Route =>
    suspended.has(account) ? { ok: false, why: `the account chosen for ${what} has a new token whose GitHub user is not confirmed yet: it is used once GitHub says who it is` } : { ok: true, account };
  const forRepo = name === undefined ? undefined : chosen(picks.repos, repoKey(GITHUB_HOST, owner, name));
  if (forRepo !== undefined) return accounts.includes(forRepo) ? held(target, forRepo) : gone(target);
  const forOwner = chosen(picks.owners, ownerKey(GITHUB_HOST, owner));
  if (forOwner !== undefined) return accounts.includes(forOwner) ? held(owner, forOwner) : gone(owner);
  if (accounts.length === 1) return { ok: true, account: accounts[0]! };
  // An owner's own call (its members, its teams) is no repository's: only the owner's default answers for it.
  if (name === undefined) return { ok: false, why: `no GitHub account is chosen for ${owner}, whose own calls go as its default account: choose one for ${owner}` };
  return { ok: false, why: `no GitHub account is chosen for ${target}: choose one for it or for ${owner}` };
}

/** github.com's host as the whole host of a remote URL (https, ssh, git or scp form), then exactly `owner/name`. */
const GITHUB_REMOTE = /^(?:(?:https?|ssh|git):\/\/(?:[^@/\s]+@)?github\.com(?::\d+)?\/|(?:[^@/:\s]+@)?github\.com:)([A-Za-z0-9][A-Za-z0-9-]*)\/([A-Za-z0-9._-]+?)(?:\.git)?\/?$/i;

/** `owner/name` of a remote URL on github.com, or null: a URL that only names github.com somewhere in its path (another host's) is not. */
export function slugOfRemote(url: string): string | null {
  const match = GITHUB_REMOTE.exec(url.trim());
  if (!match || match[2] === "." || match[2] === "..") return null;
  return `${match[1]}/${match[2]}`;
}
