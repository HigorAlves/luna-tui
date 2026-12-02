// What GitHub's redirects become, for every call the Octokit client makes. The token goes to the host a call names and no further.
// - On the same host, a redirect means the name moved (a renamed or transferred repository). Followed without the token it would answer "not found" for a private
//   repository, and "not found" reads as absent in many calls; followed with it, a call would write to a repository nobody named. So it fails as itself.
// - To another host, a read is a file that lives elsewhere (a job's log, a release asset): followed as a new request with no credential. A write is never followed.
// A read (a GET) that GitHub failed with a 5xx, or whose connection broke, is asked once more, at once: it changes nothing. A write never is, nor a read
// that got no answer in time or was refused for the rate limit.
// A call that waited its turn is looked at once more here, the last place before it goes out: a pass that ended meanwhile sends nothing.
import { FencedError } from "../../application/fence.ts";

const SECRET_HEADERS = ["authorization", "cookie", "proxy-authorization"];
const MAX_REDIRECTS = 3;

/** On the answer this fetch makes of a same-host redirect; the adapter turns it into a `RepositoryMovedError`. */
export const MOVED_HEADER = "x-luna-repository-moved";

const isRedirect = (status: number): boolean => status >= 300 && status < 400 && status !== 304;
/** A 410 is one Octokit neither tries again nor takes for a success, and no call of the adapter reads it as absent. */
const failed = (message: string, headers: Record<string, string> = {}) => new Response(JSON.stringify({ message }), { status: 410, headers: { "content-type": "application/json", ...headers } });

/** How long GitHub may take to answer a call; an upload is a file, and gets longer. */
const TIMEOUT_MS = 60_000;
const UPLOAD_TIMEOUT_MS = 10 * 60_000;

export interface GitHubFetchOptions {
  /** Whether the pass the client is of still goes on; absent, always (a person's click). */
  alive?: () => boolean;
  timeoutMs?: number;
}

/** A fetch that ends after its time. What became of the call is not known then: GitHub may have done it. */
async function timed(run: (signal: AbortSignal) => Promise<Response>, ms: number, given: AbortSignal | null | undefined): Promise<Response> {
  const timeout = AbortSignal.timeout(ms);
  try {
    return await run(given ? AbortSignal.any([given, timeout]) : timeout);
  } catch (error) {
    if (timeout.aborted) throw new Error(`no answer within ${Math.round(ms / 1000)} seconds`);
    throw error;
  }
}

/** GitHub's own failures, which a read may meet once and not twice. */
const AGAIN = new Set([500, 502, 503, 504]);

/** A read, asked a second time after a 5xx or a broken connection while its pass goes on; the second answer is the answer. */
async function readAgainOnce(send: () => Promise<Response>, alive: () => boolean, given: AbortSignal | null | undefined): Promise<Response> {
  let first: Response;
  try {
    first = await send();
  } catch (error) {
    // A connection that broke is a TypeError of fetch's; no answer in time, or a stop asked by the caller, is not asked again.
    if (!(error instanceof TypeError) || given?.aborted || !alive()) throw error;
    return send();
  }
  if (!AGAIN.has(first.status) || given?.aborted || !alive()) return first;
  return send();
}

/** `doFetch` carries the token, to GitHub alone; `elsewhere` follows a read to another host, with no credential in the request. */
export function githubFetch(doFetch: typeof fetch = fetch, elsewhere: typeof fetch = doFetch, { alive = () => true, timeoutMs }: GitHubFetchOptions = {}): typeof fetch {
  return async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const method = (init.method ?? "GET").toUpperCase();
    if (!alive()) throw new FencedError();
    const ms = timeoutMs ?? (url.host === "uploads.github.com" ? UPLOAD_TIMEOUT_MS : TIMEOUT_MS);
    const send = () => timed((signal) => doFetch(input, { ...init, redirect: "manual", signal }), ms, init.signal);
    let response = method === "GET" ? await readAgainOnce(send, alive, init.signal) : await send();
    if (!isRedirect(response.status)) return response;
    const locationOf = (from: URL, r: Response): URL | null => {
      const location = r.headers.get("location");
      return location ? new URL(location, from) : null;
    };
    let to = locationOf(url, response);
    if (!to) return failed(`${url.host} answered a redirect that names no address`);
    if (to.host === url.host) return failed("repository moved", { [MOVED_HEADER]: "1" });
    if (method !== "GET") return failed(`${url.host} answered a redirect, which a write does not follow`);
    const headers = new Headers(init.headers);
    for (const name of SECRET_HEADERS) headers.delete(name);
    for (let hop = 0; hop < MAX_REDIRECTS; hop++) {
      if (to.protocol !== "https:") return failed(`${url.host} answered a redirect that is not https`);
      const at = to.toString();
      response = await timed((signal) => elsewhere(at, { method: "GET", headers: Object.fromEntries(headers), redirect: "manual", signal }), ms, init.signal);
      if (!isRedirect(response.status)) return response;
      const next = locationOf(to, response);
      if (!next) break;
      to = next;
    }
    return failed(`${url.host} answered a redirect that could not be followed`);
  };
}
