// What GitHub's redirects become, for every call the Octokit client makes. The token goes to the host a call names and no further.
// - On the same host, a redirect means the name moved (a renamed or transferred repository). Followed without the token it would answer "not found" for a private
//   repository, and "not found" reads as absent in many calls; followed with it, a call would write to a repository nobody named. So it fails as itself.
// - To another host, a read is a file that lives elsewhere (a job's log, a release asset): followed as a new request with no credential. A write is never followed.
const SECRET_HEADERS = ["authorization", "cookie", "proxy-authorization"];
const MAX_REDIRECTS = 3;

/** On the answer this fetch makes of a same-host redirect; the adapter turns it into a `RepositoryMovedError`. */
export const MOVED_HEADER = "x-luna-repository-moved";

const isRedirect = (status: number): boolean => status >= 300 && status < 400 && status !== 304;
/** A 410 is one Octokit neither tries again nor takes for a success, and no call of the adapter reads it as absent. */
const failed = (message: string, headers: Record<string, string> = {}) => new Response(JSON.stringify({ message }), { status: 410, headers: { "content-type": "application/json", ...headers } });

/** `doFetch` carries the token, to GitHub alone; `elsewhere` follows a read to another host, with no credential in the request. */
export function githubFetch(doFetch: typeof fetch = fetch, elsewhere: typeof fetch = doFetch): typeof fetch {
  return async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const method = (init.method ?? "GET").toUpperCase();
    let response = await doFetch(input, { ...init, redirect: "manual" });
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
      response = await elsewhere(to.toString(), { method: "GET", headers: Object.fromEntries(headers), redirect: "manual", ...(init.signal ? { signal: init.signal } : {}) });
      if (!isRedirect(response.status)) return response;
      const next = locationOf(to, response);
      if (!next) break;
      to = next;
    }
    return failed(`${url.host} answered a redirect that could not be followed`);
  };
}
