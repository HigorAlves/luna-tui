// A fetch for requests that carry a secret: only https, only to the hosts the credential is bound to, and never through a redirect. A redirected read
// of a service whose files live elsewhere (GitHub's logs and assets) is followed, when asked for, as a new request with no secret in it.
export class HostNotAllowedError extends Error {}
export class RedirectRefusedError extends Error {}

export interface BoundFetchOptions {
  /** Hosts by name, with a port when it is not 443; one that starts with a dot is every host under it. */
  hosts: readonly string[];
  /** What a redirect becomes. `refuse` (the default): an error. `answer`: the 3xx itself, for a client that takes any answer but a 2xx as a failure.
   *  `without-secret`: a GET's is followed as a new request with no credential header, any other method's is answered as a 422. */
  redirects?: "refuse" | "answer" | "without-secret";
  fetch?: typeof fetch;
}

const SECRET_HEADERS = ["authorization", "cookie", "proxy-authorization", "x-api-key"];
const MAX_REDIRECTS = 3;

export function boundFetch(options: BoundFetchOptions): typeof fetch {
  const doFetch = options.fetch ?? fetch;
  const allowed = (host: string) => options.hosts.some((rule) => (rule.startsWith(".") ? host.endsWith(rule) : host === rule));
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
    // Octokit tries a thrown error again and takes a 3xx for a success; a 422 it fails on at once.
    const failed = (message: string) => new Response(JSON.stringify({ message }), { status: 422, headers: { "content-type": "application/json" } });
    if (method !== "GET") return failed(refused);
    const headers = new Headers(init.headers);
    for (const name of SECRET_HEADERS) headers.delete(name);
    let from = url;
    for (let hops = 0; isRedirect(response); hops++) {
      const location = response.headers.get("location");
      if (!location || hops === MAX_REDIRECTS) return failed(`${from.host} answered a redirect that could not be followed`);
      from = new URL(location, from);
      if (from.protocol !== "https:") return failed(`${url.host} answered a redirect that is not https`);
      response = await doFetch(from.toString(), { method: "GET", headers: Object.fromEntries(headers), redirect: "manual", ...(init.signal ? { signal: init.signal } : {}) });
    }
    return response;
  };
}
