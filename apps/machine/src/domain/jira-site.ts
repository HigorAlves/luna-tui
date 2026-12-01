// How a Jira site is named (RFC 0014). A site is its address without the scheme, lowercase (`acme.atlassian.net`); an issue's
// id is `<site>/<key>`, since `PLAT-123` can exist on two sites. A link or a source from before sites carries none: the host
// of its url says it. Pure.
import type { CanonicalTicket, JiraLink, TaskSource } from "@hardness/contracts";

const HOST = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+(?::\d{1,5})?$/;
const KEY = /^[A-Z][A-Z0-9_]{0,40}-\d{1,9}$/;
/** Any https address; its host and the rest are read apart. */
const ADDRESS = /https:\/\/[^\s<>()"'\]]+/g;

/** The site an address names: `https://acme.atlassian.net/…` or `acme.atlassian.net`. Null for anything else; plain http is never a site. */
export function siteName(address: string | null | undefined): string | null {
  const raw = (address ?? "").trim().toLowerCase();
  if (raw === "") return null;
  const host = /^https:\/\//.test(raw) ? (/^https:\/\/([^/?#]+)/.exec(raw)?.[1] ?? "") : raw.replace(/\/+$/, "");
  return HOST.test(host) ? host : null;
}

/** The site's own address: what calls and issue urls start from. */
export const siteUrl = (site: string): string => `https://${site}`;

/** An issue's page on its site. */
export const issueUrlOf = (site: string, key: string): string => `${siteUrl(site)}/browse/${key}`;

/** An issue's id: its site and its key. */
export const issueId = (site: string, key: string): string => `${site}/${key}`;

/** An issue's id apart; a bare key has no site. Null when it is neither. */
export function parseIssueId(id: string): { site: string | null; key: string } | null {
  if (KEY.test(id)) return { site: null, key: id };
  const at = id.lastIndexOf("/");
  const site = at > 0 ? siteName(id.slice(0, at)) : null;
  const key = id.slice(at + 1);
  return site && site === id.slice(0, at) && KEY.test(key) ? { site, key } : null;
}

/** The site of a ticket's link; null when neither the field nor the url says one. */
export const siteOfLink = (link: Pick<JiraLink, "url"> & { key?: string; site?: string | null }): string | null => siteName(link.site) ?? siteName(link.url);

/** The site of a `jira` source; null for any other source. */
export function siteOfSource(source: TaskSource | null | undefined): string | null {
  return source?.kind === "jira" ? (siteName(source.site) ?? siteName(source.url)) : null;
}

/** The issue an address names on its site (`/browse/KEY`, or a board's `selectedIssue=KEY`), or null. */
function issueAt(address: string): { site: string; key: string } | null {
  const site = siteName(address);
  const key = /\/browse\/([A-Z][A-Z0-9_]+-\d+)(?![A-Za-z0-9_-])/.exec(address)?.[1] ?? /[?&]selectedIssue=([A-Z][A-Z0-9_]+-\d+)(?![A-Za-z0-9_-])/.exec(address)?.[1];
  return site && key ? { site, key } : null;
}

/** The first issue a text gives the full address of, on one of `sites`. */
export function findJiraAddress(text: string, sites: readonly string[]): { site: string; key: string } | null {
  for (const [address] of text.matchAll(ADDRESS)) {
    const found = issueAt(address);
    if (found && sites.includes(found.site)) return found;
  }
  return null;
}

/** The text without the addresses of issues: a key inside one belongs to that address's site, never to another. */
export function withoutIssueAddresses(text: string): string {
  return text.replace(ADDRESS, (address) => (issueAt(address) ? "" : address));
}

/** The site of a stored ticket: its own, else its permalink's host; null for a GitHub one. */
export const siteOfTicket = (ticket: Pick<CanonicalTicket, "tool" | "permalink"> & { site?: string }): string | null => (ticket.tool === "jira" ? (siteName(ticket.site) ?? siteName(ticket.permalink)) : null);

/** How the Ticket Machine names a ticket: a Jira one by its site and key, a GitHub one by its key. */
export function ticketId(ticket: Pick<CanonicalTicket, "tool" | "permalink" | "key"> & { site?: string }): string {
  const site = siteOfTicket(ticket);
  return site ? issueId(site, ticket.key) : ticket.key;
}
