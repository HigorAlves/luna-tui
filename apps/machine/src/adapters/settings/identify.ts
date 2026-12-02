// Who a credential belongs to, asked of its own service over a fetch that is bound to the credential's host. Used by a test and by nothing that runs.
import type { CredentialIdentity } from "@hardness/contracts";
import { z } from "zod";

import { CredentialRefused, type Identify, type ServiceCredential, mainSecret } from "../../application/service-credentials.ts";
import { ATLASSIAN_API_HOST } from "../../domain/credential-host.ts";
import { boundFetch } from "./bound-fetch.ts";

/** The hosts a credential's secret may be sent to: its own, and the short list of its kind. */
export function hostsOf(credential: Pick<ServiceCredential, "kind" | "host" | "cloudId">): string[] {
  if (credential.kind === "github") return ["api.github.com", "uploads.github.com"];
  if (credential.kind === "slack") return ["slack.com", ".slack.com"];
  return credential.cloudId ? [ATLASSIAN_API_HOST] : [credential.host];
}

/** Where Jira keeps an attachment's bytes: it redirects there with an address signed for one read. */
export const JIRA_MEDIA_HOSTS = ["api.media.atlassian.com"] as const;

const GitHubUser = z.object({ id: z.number().int(), login: z.string() });
const JiraMyself = z.object({ accountId: z.string(), displayName: z.string().default(""), timeZone: z.string().nullish() });
const JiraServer = z.object({ baseUrl: z.string() });
const hostIn = (address: string): string | null => {
  try {
    return new URL(address).host;
  } catch {
    return null;
  }
};
const SlackAuth = z.object({ ok: z.literal(true), team_id: z.string(), team: z.string().default(""), user_id: z.string(), user: z.string().default("") });
const SlackRefusal = z.object({ ok: z.literal(false), error: z.string().default("unknown_error") });

const TIMEOUT_MS = 15_000;
const scopesOf = (response: Response): string[] => (response.headers.get("x-oauth-scopes") ?? "").split(",").map((scope) => scope.trim()).filter(Boolean);
const iso = (value: string | null): string | null => (value && !Number.isNaN(Date.parse(value)) ? new Date(value).toISOString() : null);

export function identify(options: { fetch?: typeof fetch; now?: () => Date } = {}): Identify {
  const now = options.now ?? (() => new Date());
  return async (credential) => {
    const secret = mainSecret(credential) ?? "";
    const doFetch = boundFetch({ hosts: hostsOf(credential), ...(options.fetch ? { fetch: options.fetch } : {}) });
    const ask = async (url: string, init: RequestInit): Promise<{ response: Response; json: unknown }> => {
      let response: Response;
      try {
        response = await doFetch(url, { ...init, signal: AbortSignal.timeout(TIMEOUT_MS) });
      } catch (error) {
        throw new CredentialRefused("unreachable", `${credential.host} was not reached: ${error instanceof Error ? error.message : String(error)}`);
      }
      if (response.status === 401) throw expired(credential, now()) ? new CredentialRefused("expired", `${credential.host} refused the token, which expired`) : new CredentialRefused("unauthorized", `${credential.host} refused the token`);
      if (response.status === 429 || (response.status === 403 && response.headers.get("x-ratelimit-remaining") === "0")) throw new CredentialRefused("rate_limited", `${credential.host} has a rate limit on this token now`);
      if (response.status === 403) throw new CredentialRefused("missing_scope", `${credential.host} does not let this token read its own account`);
      if (!response.ok) throw new CredentialRefused("unreachable", `${credential.host} answered ${response.status}`);
      const json: unknown = await response.json().catch(() => null);
      return { response, json };
    };
    const read = <T>(shape: z.ZodType<T>, json: unknown): T => {
      const parsed = shape.safeParse(json);
      if (!parsed.success) throw new CredentialRefused("unreachable", `${credential.host} did not answer as its service does`);
      return parsed.data;
    };

    if (credential.kind === "github") {
      const { response, json } = await ask("https://api.github.com/user", { headers: { Authorization: `Bearer ${secret}`, Accept: "application/vnd.github+json", "User-Agent": "luna-machine" } });
      const { id, login } = read(GitHubUser, json);
      return { identity: { id, login }, scopes: scopesOf(response), expiresAt: iso(response.headers.get("github-authentication-token-expiration")) };
    }
    if (credential.kind === "jira") {
      const base = credential.cloudId ? `https://${ATLASSIAN_API_HOST}/ex/jira/${credential.cloudId}` : credential.site;
      const headers = { Authorization: `Basic ${Buffer.from(`${credential.email}:${secret}`).toString("base64")}`, Accept: "application/json" };
      if (credential.cloudId) {
        // The site was typed and the secret goes to another host: only Atlassian says whose the cloud id is.
        const info = read(JiraServer, (await ask(`${base}/rest/api/3/serverInfo`, { headers })).json);
        const site = hostIn(info.baseUrl);
        if (site !== credential.host) throw new CredentialRefused("unauthorized", `the cloud id is of ${site ?? "another site"}, not of ${credential.host}`);
      }
      const { json } = await ask(`${base}/rest/api/3/myself`, { headers });
      const me = read(JiraMyself, json);
      return { identity: { site: credential.site ?? "", accountId: me.accountId, displayName: me.displayName, timeZone: me.timeZone ?? null } satisfies CredentialIdentity, scopes: null, expiresAt: credential.expiresAt };
    }
    const { response, json } = await ask("https://slack.com/api/auth.test", { method: "POST", headers: { Authorization: `Bearer ${secret}`, "Content-Type": "application/x-www-form-urlencoded" } });
    const refused = SlackRefusal.safeParse(json);
    if (refused.success) throw slackRefusal(refused.data.error);
    const me = read(SlackAuth, json);
    return { identity: { teamId: me.team_id, teamName: me.team, userId: me.user_id, userName: me.user }, scopes: scopesOf(response), expiresAt: null };
  };
}

const expired = (credential: ServiceCredential, now: Date): boolean => credential.expiresAt !== null && Date.parse(credential.expiresAt) <= now.getTime();

function slackRefusal(word: string): CredentialRefused {
  const known = /^[a-z_]{1,40}$/.test(word) ? word : "unknown_error";
  if (known === "token_expired") return new CredentialRefused("expired", "Slack says the token expired");
  if (known === "missing_scope" || known === "not_allowed_token_type") return new CredentialRefused("missing_scope", `Slack says ${known}`);
  if (known === "ratelimited") return new CredentialRefused("rate_limited", "Slack has a rate limit on this token now");
  if (["invalid_auth", "not_authed", "account_inactive", "token_revoked", "no_permission"].includes(known)) return new CredentialRefused("unauthorized", `Slack refused the token: ${known}`);
  return new CredentialRefused("unreachable", `Slack answered ${known}`);
}
