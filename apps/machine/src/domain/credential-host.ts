// The one host a credential's secret is sent to, read from what a client typed. A value that is not exactly a host (a path, a port, a user part,
// an address, a look-alike of the one supported) is refused, so a secret cannot be pointed elsewhere by how the host is spelled.
export class UnsupportedHostError extends Error {}

export const GITHUB_HOST = "github.com";
export const SLACK_HOST = "slack.com";
/** Where a Jira token with a `cloudId` is sent instead of its site. */
export const ATLASSIAN_API_HOST = "api.atlassian.com";

/** `github.com`, and nothing that only looks like it. */
export function githubHost(host: string): string {
  if (host.trim().toLowerCase() !== GITHUB_HOST) throw new UnsupportedHostError("only github.com is supported");
  return GITHUB_HOST;
}

const DNS_NAME = /^(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$/;
const LOCAL = /(?:^|\.)(?:localhost|local|internal|lan|home|arpa)$/;

/** A Jira site as its address, `https://acme.atlassian.net`: a bare host or an https address, and nothing beside the name. */
export function jiraSite(site: string): string {
  const refused = new UnsupportedHostError("the Jira site must be its https address with nothing after the name, like https://acme.atlassian.net");
  const typed = site.trim();
  const name = (/^https:\/\//i.test(typed) ? typed.slice("https://".length) : typed).replace(/\/$/, "").toLowerCase();
  if (!DNS_NAME.test(name) || LOCAL.test(name)) throw refused;
  return `https://${name}`;
}

export const hostOfSite = (site: string): string => new URL(site).hostname;
