// The GitHub accounts the machine holds, and which one each repository uses. The accounts and their secrets belong to the credential store (settings); the
// choices ("picks") are kept here. `RoutedGitHub` reads both on every call, so a credential added, replaced or removed counts at once.
import { GITHUB_HOST, type Picks, ownerKey, repoKey } from "@hardness/domain/github";
import type { GitHub } from "@application/shared/github.ts";

/** One account, as the credential store hands it out. The secret is read when a call needs it and never kept beside the account. */
export interface GitHubAccount {
  /** The credential's id (`env-github` for the environment's). */
  id: string;
  host: string;
  /** Null until a test or a first call filled it. */
  login: string | null;
  token(): string | Promise<string>;
  /** Its secret was replaced and GitHub has not said yet whose the new one is: its picks answer for nothing until then. */
  suspended?: boolean;
}

export interface GitHubAccountStore {
  list(): readonly GitHubAccount[] | Promise<readonly GitHubAccount[]>;
}

/** Which account each owner and repository uses. Keys are lower case. */
export interface GitHubPicks {
  all(): Promise<Picks>;
  /** Null clears the choice. */
  setOwner(host: string, owner: string, account: string | null): Promise<void>;
  setRepo(host: string, owner: string, name: string, account: string | null): Promise<void>;
  /** Clears every choice of an account. */
  forget(account: string): Promise<void>;
}

/** The picks, and who hears of a change of one before its answer. */
export interface HeardPicks extends GitHubPicks {
  onChange(listener: () => void): () => void;
}

export function heardPicks(picks: GitHubPicks): HeardPicks {
  const listeners = new Set<() => void>();
  const tell = () => {
    for (const listener of listeners) listener();
  };
  return {
    all: () => picks.all(),
    setOwner: async (...args) => {
      await picks.setOwner(...args);
      tell();
    },
    setRepo: async (...args) => {
      await picks.setRepo(...args);
      tell();
    },
    // Heard only when a choice was taken away: that changes where calls go. Nothing to take away changes nothing, and the passes under way, some of them begun
    // after the change that made it be asked (another user's token under an id, found late), are not ended for it.
    forget: async (account) => {
      const { owners, repos } = await picks.all();
      const had = [...Object.values(owners), ...Object.values(repos)].includes(account);
      await picks.forget(account);
      if (had) tell();
    },
    onChange: (listener) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
}

/** An account with the client its calls go through. */
export interface ConnectedAccount {
  id: string;
  host: string;
  login: string | null;
  github: GitHub;
  /** A digest of the client's token: the same while the token is. Absent, the client itself says it. */
  key?: string;
}

/** The environment's one account (`GITHUB_TOKEN`, else `GH_TOKEN`), or none. */
export function envAccounts(token: string | null): GitHubAccountStore {
  const accounts: GitHubAccount[] = token ? [{ id: "env-github", host: GITHUB_HOST, login: null, token: () => token }] : [];
  return { list: () => accounts };
}

/** Picks kept in memory, for tests and for a machine with no database. */
export function memoryPicks(): GitHubPicks {
  const owners = new Map<string, string>();
  const repos = new Map<string, string>();
  const set = (map: Map<string, string>, key: string, account: string | null) => void (account === null ? map.delete(key) : map.set(key, account));
  return {
    all: async () => ({ owners: Object.fromEntries(owners), repos: Object.fromEntries(repos) }),
    setOwner: async (host, owner, account) => set(owners, ownerKey(host, owner), account),
    setRepo: async (host, owner, name, account) => set(repos, repoKey(host, owner, name), account),
    forget: async (account) => {
      for (const map of [owners, repos]) for (const [key, value] of map) if (value === account) map.delete(key);
    },
  };
}
