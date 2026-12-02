// Git's credentials by repository: the machine answers git's helper (credential-helper.mjs) over a unix socket that only this user can open, so no token is in an
// environment a child process could inherit or print, and none is written to a file. `credential.useHttpPath` makes git name the repository it reaches, and the
// account is the one the API's own calls use: the same choice, the same refusal.
import { chmodSync, mkdtempSync, rmSync } from "node:fs";
import { type Server, createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import type { GitHubAccount } from "../../application/github-accounts.ts";
import { NoAccountError, messageOf } from "../../application/github.ts";
import { GITHUB_HOST, parseRepo } from "../../domain/github-routing.ts";

export const HELPER_FILE = "credential-helper.mjs";
export const HELPER_PATH = fileURLToPath(new URL(`./${HELPER_FILE}`, import.meta.url));
export const SOCKET_ENV = "LUNA_GIT_CREDENTIAL_SOCKET";
/** A request is a line of a few hundred bytes. */
const REQUEST_MAX = 8 * 1024;

export interface CredentialRequest {
  protocol: string;
  host: string;
  path: string;
}
/** `quit` stops git; nothing at all leaves git to go on as it would without the machine. */
export type CredentialAnswer = { username?: string; password?: string; quit?: string };

/** The `owner/name` of the path git asks about (`owner/name.git`, a wiki's, an LFS address below it); null when it names none. */
export function slugOfPath(path: string): string | null {
  const parts = path.replace(/^\/+/, "").replace(/\/$/, "").split("/");
  // A `.` or `..` anywhere, or an empty part, may lead the request to another repository than the one the token is chosen for.
  if (parts.some((part) => part === "" || part === "." || part === "..")) return null;
  const [owner = "", name = ""] = parts;
  return parseRepo(`${GITHUB_HOST}/${owner}/${name.replace(/\.git$/i, "").replace(/\.wiki$/i, "")}`)?.slug ?? null;
}

export function gitCredentialAnswer(github: { tokenOf(slug: string): Promise<string> }): (request: CredentialRequest) => Promise<CredentialAnswer> {
  return async ({ protocol, host, path }) => {
    if (protocol !== "https" || host.toLowerCase() !== GITHUB_HOST) return {};
    const slug = slugOfPath(path);
    if (!slug) return { quit: "git names no repository, so no GitHub account can be chosen for it" };
    try {
      return { username: "x-access-token", password: await github.tokenOf(slug) };
    } catch (error) {
      // No account is no reason to let git ask the person's own login instead: it would push as whoever that is.
      if (error instanceof NoAccountError) return { quit: error.message };
      return { quit: `the account of ${slug} could not be read: ${messageOf(error)}` };
    }
  };
}

export interface GitCredentialsOptions {
  github: { tokenOf(slug: string): Promise<string> };
  /** Every account, to know whether the machine answers for git on this host. */
  accounts: () => Promise<readonly Pick<GitHubAccount, "id">[]> | readonly Pick<GitHubAccount, "id">[];
  /** Whether a GitHub credential was deleted, and nothing was given in its place: git is still answered here then, and stopped. */
  deleted?: () => boolean;
  /** The environment git inherits; the machine's own. */
  env?: NodeJS.ProcessEnv;
}

/**
 * The socket, and git's settings that lead to it. Under compose the settings are the container's own (compose.yaml) and stay. On a host (`pnpm dev`) git has the
 * person's credentials: they are replaced for github.com while the machine has any GitHub credential, or had one that was deleted, since a keychain knows one
 * login and would push as it whatever was chosen. With no credential ever, git is the person's.
 */
export class GitCredentials {
  private readonly env: NodeJS.ProcessEnv;
  private server: Server | null = null;
  private dir: string | null = null;
  /** The settings added, and how many there were before. */
  private added: { from: number; count: number } | null = null;

  constructor(private readonly options: GitCredentialsOptions) {
    this.env = options.env ?? process.env;
  }

  async start(): Promise<void> {
    if (this.server) return;
    const answer = gitCredentialAnswer(this.options.github);
    const server = createServer((client) => {
      let line = "";
      let asked = false;
      client.on("error", () => client.destroy());
      client.setTimeout(15_000, () => client.destroy());
      client.on("data", (chunk) => {
        line += chunk;
        if (asked || (!line.includes("\n") && line.length <= REQUEST_MAX)) return;
        asked = true;
        const request = line.length > REQUEST_MAX ? null : requestOf(line.slice(0, line.indexOf("\n")));
        if (!request) return void client.destroy();
        void answer(request).then(
          (said) => client.end(JSON.stringify(said)),
          () => client.destroy(),
        );
      });
    });
    // The folder is 0700 from the start, so the socket is closed to others before its own mode is set.
    const dir = mkdtempSync(join(tmpdir(), "luna-git-"));
    const path = join(dir, "s");
    try {
      await new Promise<void>((resolve, reject) => {
        server.once("error", reject);
        server.listen(path, resolve);
      });
      chmodSync(path, 0o600);
    } catch (error) {
      server.close();
      rmSync(dir, { recursive: true, force: true });
      throw error;
    }
    server.unref();
    this.server = server;
    this.dir = dir;
    this.env[SOCKET_ENV] = path;
    await this.accountsChanged();
  }

  async stop(): Promise<void> {
    this.uninstall();
    delete this.env[SOCKET_ENV];
    const { server, dir } = this;
    this.server = null;
    this.dir = null;
    if (server) await new Promise<void>((resolve) => server.close(() => resolve()));
    if (dir) rmSync(dir, { recursive: true, force: true });
  }

  /** The accounts changed: git on this host is led here while there is any GitHub credential, or one was deleted; else it is the person's own again. */
  async accountsChanged(): Promise<void> {
    const ours = this.server !== null && ((await this.options.accounts()).length > 0 || (this.options.deleted?.() ?? false));
    if (ours) this.install();
    else this.uninstall();
  }

  private install(): void {
    if (this.added) return;
    const from = Number(this.env.GIT_CONFIG_COUNT ?? "0") || 0;
    const values = Array.from({ length: from }, (_, i) => this.env[`GIT_CONFIG_VALUE_${i}`] ?? "");
    if (values.some((v) => v.includes(HELPER_FILE))) return;
    const settings: Array<[string, string]> = [
      // An empty helper forgets every one named before it: the person's keychain is not asked for github.com.
      [`credential.https://${GITHUB_HOST}.helper`, ""],
      [`credential.https://${GITHUB_HOST}.helper`, `!'${process.execPath}' '${HELPER_PATH}'`],
      [`credential.https://${GITHUB_HOST}.useHttpPath`, "true"],
    ];
    settings.forEach(([key, value], i) => {
      this.env[`GIT_CONFIG_KEY_${from + i}`] = key;
      this.env[`GIT_CONFIG_VALUE_${from + i}`] = value;
    });
    this.env.GIT_CONFIG_COUNT = String(from + settings.length);
    this.added = { from, count: settings.length };
  }

  private uninstall(): void {
    if (!this.added) return;
    const { from, count } = this.added;
    for (let i = from; i < from + count; i++) {
      delete this.env[`GIT_CONFIG_KEY_${i}`];
      delete this.env[`GIT_CONFIG_VALUE_${i}`];
    }
    if (from === 0) delete this.env.GIT_CONFIG_COUNT;
    else this.env.GIT_CONFIG_COUNT = String(from);
    this.added = null;
  }
}

function requestOf(line: string): CredentialRequest | null {
  try {
    const { protocol, host, path } = JSON.parse(line) as Record<string, unknown>;
    return typeof protocol === "string" && typeof host === "string" && typeof path === "string" ? { protocol, host, path } : null;
  } catch {
    return null;
  }
}
