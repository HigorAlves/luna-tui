// Which stops a retry can fix: an environment that hiccuped (a fetch that failed, a closed connection, a registry that timed out, a proxy that
// answered badly, a container name still taken), as against one a retry cannot fix (a lockfile that does not match, a full disk, a host the
// allow-list blocks, a missing credential, an image that does not build). Pure: the pipeline retries what this says, twice, and then asks a person.

/** Retries before a transient failure becomes a gate. */
export const TRANSIENT_RETRIES = 2;
/** The wait before each retry: 30 s, then 2 min. */
export const TRANSIENT_BACKOFF_MS: readonly number[] = [30_000, 120_000];

/** What the network does to an install: the text names one of these. */
const NETWORK: Array<[RegExp, string]> = [
  [/UND_ERR_SOCKET|socket hang up|Client network socket disconnected|connection (?:was )?(?:reset|closed|terminated)|closed the connection|ECONNRESET|EPIPE/i, "a connection closed under the install (network)"],
  [/EAI_AGAIN/i, "a DNS lookup failed for a moment (network)"],
  [/ETIMEDOUT|UND_ERR_CONNECT_TIMEOUT|registry[^\n]{0,80}timed? ?out|network[^\n]{0,40}timed? ?out/i, "the registry timed out (network)"],
  [/EPROTO|wrong version number|unexpected eof while reading|ssl routines/i, "a protocol error on the way to the registry (network)"],
  [/\b50[234]\b|Bad Gateway|Service Unavailable|Gateway Time-?out/i, "the registry or the proxy answered 5xx (network)"],
  [/fetch failed/i, "a fetch failed (network)"],
];

/** A text that says waiting will not help: a refusal, a wrong file, a full disk. It wins over a network word in the same log. */
const PERMANENT = /YN0028|YN0018|YN0016|EINTEGRITY|checksum|integrity|lockfile[^\n]{0,60}(?:would have been modified|does not match|not up to date|out of date|needs to be updated)|frozen-lockfile|OUTDATED_LOCKFILE|ENOSPC|no space left|EACCES|EPERM|\b40[0134]\b|blocked|not allowed|allow-?list|is not in the repository's image|differs from the repository's own/i;

const text = (value: unknown): string => (typeof value === "string" ? value : "");

/**
 * The cause, in a few words, when a stop is an environment failure a retry can fix; null when it is not one. Only an install is read for its
 * text: the other environment steps (a credential, seccomp, a runtime, the network policy, git's identity) are changes a person or the repo makes.
 */
export function transientCause(detail: Record<string, unknown> | undefined): string | null {
  if (!detail || detail.escalation !== "env_broken" || detail.step !== "install") return null;
  // The command line in the reason (`pnpm install --frozen-lockfile`) says what ran, not what went wrong.
  const log = `${text(detail.reason).replace(/`[^`]*`/g, "")}\n${text(detail.logTail)}\n${text(detail.error)}`;
  if (PERMANENT.test(log)) return null;
  return NETWORK.find(([pattern]) => pattern.test(log))?.[1] ?? null;
}

/** The cause, in a few words, when a thrown error is one a retry can fix (a container name still taken, the egress proxy's protocol error); null otherwise. */
export function transientError(message: string): string | null {
  if (/The container name .{1,200} is already in use|Conflict\. The container name/i.test(message)) return "a container with the same name was still there";
  if (/egress[^\n]{0,60}proxy[^\n]{0,80}protocol|proxy[^\n]{0,60}protocol error|protocol error[^\n]{0,60}proxy/i.test(message)) return "the egress proxy answered with a protocol error";
  return null;
}
