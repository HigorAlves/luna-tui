// A fetch for requests that carry a secret: only https, only to the hosts the credential is bound to, and never through a redirect. A redirected read
// whose file lives elsewhere (GitHub's logs and assets, Jira's attachments) is followed, when asked for, as a new request with no secret in it. A redirect
// to the credential's own host is never followed: without the secret it would answer "not found" for what is only under another name.
export class HostNotAllowedError extends Error {}
export class RedirectRefusedError extends Error {}

export interface BoundFetchOptions {
  /** Hosts by name, with a port when it is not 443; one that starts with a dot is every host under it. */
  hosts: readonly string[];
  /** What a redirect becomes. `refuse` (the default): an error. `answer`: the 3xx itself, for a client that takes any answer but a 2xx as a failure.
   *  `without-secret`: a GET's is followed elsewhere as a new request with no credential header; anything else is answered as a 410, which no client here
   *  takes for "not there" or tries again. */
  redirects?: "refuse" | "answer" | "without-secret";
  /** Where `without-secret` may follow to; absent, any host but the credential's own. */
  followTo?: readonly string[];
  /** What is said of a redirect to the credential's own host: what was asked for is under another name. */
  moved?: (url: URL) => string;
  fetch?: typeof fetch;
}

const SECRET_HEADERS = ["authorization", "cookie", "proxy-authorization", "x-api-key"];
const MAX_REDIRECTS = 3;

export function boundFetch(options: BoundFetchOptions): typeof fetch {
  const doFetch = options.fetch ?? fetch;
  const within = (host: string, rules: readonly string[]) => rules.some((rule) => (rule.startsWith(".") ? host.endsWith(rule) : host === rule));
  const allowed = (host: string) => within(host, options.hosts);
  const isRedirect = (response: Response) => response.type === "opaqueredirect" || (response.status >= 300 && response.status < 400 && response.status !== 304);

  return async (input, init = {}) => {
    // A Request object carries its own method and headers; no client here sends one, so none is taken rather than half read.
    if (input instanceof Request) throw new TypeError("a bound fetch takes a url");
    const url = new URL(String(input));
    const method = (init.method ?? "GET").toUpperCase();
    // The message names the host alone: a query may hold something private.
    if (url.protocol !== "https:" || !allowed(url.host) || url.username !== "" || url.password !== "") throw new HostNotAllowedError(`refused to send a credential to ${url.host}`);
    let response = await doFetch(url.toString(), { ...init, method, redirect: "manual" });
    if (!isRedirect(response) || options.redirects === "answer") return response;
    const refused = `${url.host} answered a redirect, which is not followed with a credential`;
    if (options.redirects !== "without-secret") throw new RedirectRefusedError(refused);
    // Octokit tries a thrown error again and takes a 3xx for a success; a 410 it fails on at once.
    const failed = (message: string) => new Response(JSON.stringify({ message }), { status: 410, headers: { "content-type": "application/json" } });
    const headers = new Headers(init.headers);
    for (const name of SECRET_HEADERS) headers.delete(name);
    let from = url;
    for (let hops = 0; isRedirect(response); hops++) {
      const location = response.headers.get("location");
      if (!location || hops === MAX_REDIRECTS) return failed(`${from.host} answered a redirect that could not be followed`);
      from = new URL(location, from);
      if (allowed(from.host)) return failed(options.moved?.(url) ?? `${url.host} says it is at another address`);
      if (method !== "GET") return failed(refused);
      if (from.protocol !== "https:") return failed(`${url.host} answered a redirect that is not https`);
      if (options.followTo && !within(from.host, options.followTo)) return failed(refused);
      response = await doFetch(from.toString(), { method: "GET", headers: Object.fromEntries(headers), redirect: "manual", ...(init.signal ? { signal: init.signal } : {}) });
    }
    return response;
  };
}
