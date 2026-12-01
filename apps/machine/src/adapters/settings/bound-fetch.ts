// A fetch for requests that carry a secret: only https, only to the hosts the credential is bound to, and never through a redirect. A redirected read
// of a service whose files live elsewhere (GitHub's logs and assets) is followed, when asked for, as a new request with no secret in it.
export class HostNotAllowedError extends Error {}
export class RedirectRefusedError extends Error {}

export interface BoundFetchOptions {
  /** Hosts by name; one that starts with a dot is every host under it. */
  hosts: readonly string[];
  /** Follow a GET's redirect without the credential headers. Default: refuse it. */
  followWithoutSecret?: boolean;
  fetch?: typeof fetch;
}

const SECRET_HEADERS = ["authorization", "cookie", "proxy-authorization", "x-api-key"];
const MAX_REDIRECTS = 3;

export function boundFetch(options: BoundFetchOptions): typeof fetch {
  const doFetch = options.fetch ?? fetch;
  const allowed = (host: string) => options.hosts.some((rule) => (rule.startsWith(".") ? host.endsWith(rule) : host === rule));
  const isRedirect = (response: Response) => response.type === "opaqueredirect" || (response.status >= 300 && response.status < 400 && response.status !== 304);

  return async (input, init = {}) => {
    const request = new Request(input as RequestInfo, { ...init, redirect: "manual", ...(init.body && typeof (init.body as { getReader?: unknown }).getReader === "function" ? { duplex: "half" as const } : {}) });
    const url = new URL(request.url);
    // The message names the host alone: a query may hold something private.
    if (url.protocol !== "https:" || !allowed(url.hostname) || url.port !== "" || url.username !== "" || url.password !== "") throw new HostNotAllowedError(`refused to send a credential to ${url.hostname}`);
    let response = await doFetch(url.toString(), { ...init, method: request.method, headers: Object.fromEntries(request.headers), redirect: "manual" });
    if (!isRedirect(response)) return response;
    if (!options.followWithoutSecret || request.method !== "GET") throw new RedirectRefusedError(`${url.hostname} answered a redirect, which is not followed with a credential`);
    const headers = new Headers(request.headers);
    for (const name of SECRET_HEADERS) headers.delete(name);
    let from = url;
    for (let hops = 0; isRedirect(response); hops++) {
      const location = response.headers.get("location");
      if (!location || hops === MAX_REDIRECTS) throw new RedirectRefusedError(`${from.hostname} answered a redirect that could not be followed`);
      from = new URL(location, from);
      if (from.protocol !== "https:") throw new RedirectRefusedError(`${url.hostname} answered a redirect that is not https`);
      response = await doFetch(from.toString(), { method: "GET", headers: Object.fromEntries(headers), redirect: "manual", ...(init.signal ? { signal: init.signal } : {}) });
    }
    return response;
  };
}
