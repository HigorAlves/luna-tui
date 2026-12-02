// Where a push goes, looked at before it goes. Once the machine answers git for its accounts (credential-socket.ts), a push is the account's of the repository it
// reaches: so `origin` must be that repository on github.com over https, and nothing of a checkout's own settings may lead it elsewhere, carry a credential of its
// own (a user or a token in the address, an extra header) or skip a check. Where the machine does not answer (a host with the person's own git alone), git is theirs.
import { GITHUB_HOST, parseRepo } from "../../domain/github-routing.ts";
import { at } from "./machine-repo.ts";
import { HOST_GIT } from "./worktree.ts";
import { HELPER_FILE, SOCKET_ENV } from "./credential-socket.ts";

type Run = (command: string, args: string[]) => Promise<{ code: number; stdout: string; stderr: string }>;

/** Whether git, with this environment, asks the machine for github.com's credentials. */
export function gitIsAnswered(env: NodeJS.ProcessEnv): boolean {
  return Boolean(env[SOCKET_ENV]) && Object.entries(env).some(([name, value]) => name.startsWith("GIT_CONFIG_VALUE_") && value?.includes(HELPER_FILE));
}

/** An ssh remote of GitHub's goes over https, where the account is: there is no key of an account. */
const OVER_HTTPS = ["git@github.com:", "ssh://git@github.com/"].flatMap((from) => ["-c", `url.https://${GITHUB_HOST}/.insteadOf=${from}`]);

/** The `owner/name` of a plain https address of GitHub's; null for any other, one with a user in it included. */
function slugOfUrl(url: string): string | null {
  const match = /^https:\/\/github\.com\/([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?$/.exec(url);
  return match ? (parseRepo(`${GITHUB_HOST}/${match[1]}/${match[2]}`)?.slug ?? null) : null;
}

export type PushRemote = { args: string[]; slug: string | null } | { refused: string };

/** What a push to `origin` carries beside its own arguments (of the workspace or checkout at `path`), or why it is refused. */
export async function pushRemote(run: Run, path: string, env: NodeJS.ProcessEnv = process.env): Promise<PushRemote> {
  if (!gitIsAnswered(env)) return { args: [], slug: null };
  const git = (...args: string[]) => run("git", [...HOST_GIT, ...OVER_HTTPS, ...at(path), ...args]);
  const urls = async (...args: string[]) => {
    const out = await git("remote", "get-url", "--all", ...args, "origin");
    return out.code === 0 ? out.stdout.split("\n").map((line) => line.trim()).filter(Boolean) : [];
  };
  const [push, fetch, vcs] = [await urls("--push"), await urls(), await git("config", "--get", "remote.origin.vcs")];
  if (push.length === 0) return { refused: "the checkout has no origin" };
  if (push.length > 1) return { refused: "origin pushes to more than one address" };
  if (vcs.code === 0 && vcs.stdout.trim()) return { refused: "origin names a remote helper (remote.origin.vcs)" };
  const url = push[0]!;
  const slug = slugOfUrl(url);
  // The address itself is not said: it may hold a secret.
  if (!slug) return { refused: `origin does not push to a plain https://${GITHUB_HOST}/owner/name address, with no user in it` };
  if (fetch.length !== 1 || slugOfUrl(fetch[0]!)?.toLowerCase() !== slug.toLowerCase()) return { refused: `origin pushes to another repository (${slug}) than it is read from` };
  // As narrow as a setting of the repository's own can be, and later: it is this one that counts.
  const own = [["extraHeader", ""], ["sslVerify", "true"], ["followRedirects", "false"]].flatMap(([key, value]) => ["-c", `http.${key}=${value}`, "-c", `http.${url}.${key}=${value}`]);
  // What git itself makes of it, for this very address: a setting more specific still would win over these, and a redirect leads the token elsewhere.
  const follows = await git(...own, "config", "--get-urlmatch", "http.followRedirects", url);
  if (follows.stdout.trim() !== "false") return { refused: "git would follow a redirect for origin: a setting of the checkout's own says so" };
  return { args: [...OVER_HTTPS, ...own], slug };
}
