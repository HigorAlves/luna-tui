// The settings and credentials, and the GitHub, Jira and Slack clients behind one stable port each. A credential stored, replaced or deleted over the API
// swaps the client behind its port with no restart; what the rest of the machine holds stays the same object. `hot-swap.ts` stops and starts the loops
// around a swap.
import { randomUUID } from "node:crypto";

import { createGitHub } from "../adapters/github/octokit.ts";
import { GitCredentials } from "../adapters/git/credential-socket.ts";
import { PgGitHubPicks } from "../adapters/persistence/github-picks.ts";
import { PgIdempotencyStore } from "../adapters/persistence/idempotency-store.ts";
import { pgSettings } from "../adapters/persistence/settings-store.ts";
import { type BoundFetchOptions, boundFetch } from "../adapters/settings/bound-fetch.ts";
import { credentialFiles } from "../adapters/settings/credential-files.ts";
import { hostsOf, identify } from "../adapters/settings/identify.ts";
import { createSlack } from "../adapters/slack/web-api.ts";
import { type GitHubAccountStore, type GitHubPicks, memoryPicks } from "../application/github-accounts.ts";
import { RoutedGitHub } from "../application/routed-github.ts";
import { Fence } from "../application/fence.ts";
import { hotPort } from "../application/hot-port.ts";
import { type ServiceCredential, ServiceCredentials, mainSecret } from "../application/service-credentials.ts";
import { Settings } from "../application/settings.ts";
import { type Slack, noTokenSlack } from "../application/slack.ts";
import type { Config } from "../config.ts";
import { GITHUB_HOST, SLACK_HOST, hostOfSite } from "../domain/credential-host.ts";
import type { CredentialKind, SettingsArea } from "@hardness/contracts";
import type { Machine } from "./machine.ts";

type Given = Pick<Config, "githubToken" | "jira" | "slack" | "slackInbox">;

/** The credentials the environment gives, under their fixed ids. Nothing is read from a legacy file for these three kinds. */
export function environmentCredentials(config: Given): ServiceCredential[] {
  const base = { source: "env" as const, site: null, email: null, cloudId: null, expiresAt: null, identity: null, scopes: null, problem: null, createdAt: null, updatedAt: null };
  const found: ServiceCredential[] = [];
  if (config.githubToken) found.push({ ...base, id: "env-github", kind: "github", host: GITHUB_HOST, secrets: { token: config.githubToken } });
  if (config.jira) {
    const { site, email, token, cloudId, tokenExpiresAt } = config.jira;
    found.push({ ...base, id: "env-jira", kind: "jira", host: hostOfSite(site), site, email, cloudId, expiresAt: tokenExpiresAt, secrets: { token } });
  }
  const { userToken, appToken } = config.slackInbox;
  if (userToken || config.slack) found.push({ ...base, id: "env-slack", kind: "slack", host: SLACK_HOST, secrets: { ...(userToken ? { userToken } : {}), ...(appToken ? { appToken } : {}), ...(config.slack ? { botToken: config.slack.token } : {}) } });
  return found;
}

/** What an area that is not there yet starts as: on where the environment's credential served it before there were settings, off where nothing ran, and
 *  undecided (null) while its credential is not there. A kind a person stored or deleted a credential of is that person's to turn on. */
export function decided(credentials: Pick<ServiceCredentials, "all">, area: SettingsArea): boolean | null {
  const ran = (kind: CredentialKind): boolean => credentials.all().some((credential) => credential.kind === kind && credential.source !== "store" && Object.keys(credential.secrets).length > 0);
  if (area === "github" || area === "jira" || area === "slack") return ran(area) || null;
  if (area === "tickets") return ran("github") || ran("jira") || null;
  return false;
}

/** What a client needs to be built again: another one of these is another client. */
export const clientOf = (credential: ServiceCredential | null): string => (credential ? JSON.stringify([credential.id, credential.host, credential.site, credential.email, credential.cloudId, credential.secrets]) : "");

export interface LiveOptions {
  /** Which account each owner and repository uses; absent, none is chosen. */
  picks?: GitHubPicks;
  /** Tests pass a fake: what every built client calls. */
  fetch?: typeof fetch;
}

export function livePorts(credentials: ServiceCredentials, options: LiveOptions = {}) {
  const bound = (credential: ServiceCredential, redirects: Pick<BoundFetchOptions, "redirects" | "followTo">) => boundFetch({ hosts: hostsOf(credential), ...redirects, ...(options.fetch ? { fetch: options.fetch } : {}) });
  // Every GitHub call goes as its repository's account (`RoutedGitHub`), read at the call: a credential that changes counts from the next one on.
  const accounts: GitHubAccountStore = {
    list: () => credentials.active("github").map((c) => ({ id: c.id, host: c.host, login: (c.identity as { login?: string } | null)?.login ?? null, token: () => mainSecret(c)! })),
  };
  const picks = options.picks ?? memoryPicks();
  const routed = new RoutedGitHub({
    store: accounts,
    picks,
    // GitHub's logs and release files are elsewhere, behind a redirect (`githubFetch`): read there without the token.
    connect: (token) => createGitHub(token, boundFetch({ hosts: hostsOf({ kind: "github", host: GITHUB_HOST, cloudId: null }), redirects: "answer", ...(options.fetch ? { fetch: options.fetch } : {}) }), options.fetch ?? fetch),
  });
  /** Any account or site, its secret or its place in the order: the GitHub and the Jira loops start again when one changes. */
  const all = (kind: CredentialKind): string => JSON.stringify(credentials.active(kind).map(clientOf));
  const slack = (): Slack => {
    const credential = credentials.primary("slack");
    return credential ? createSlack(mainSecret(credential)!, { fetch: bound(credential, { redirects: "answer" }) }) : noTokenSlack();
  };
  const hot = { slack: hotPort(slack()) };
  const wanted = (kind: CredentialKind): string => (kind === "slack" ? clientOf(credentials.primary(kind)) : all(kind));
  const built: Record<CredentialKind, string> = { github: wanted("github"), jira: wanted("jira"), slack: clientOf(credentials.primary("slack")) };
  return {
    github: routed.github,
    routed,
    accounts,
    picks,
    slack: hot.slack.port,
    /** Whether the client in use is not the one the credentials ask for. */
    stale: (kind: CredentialKind): boolean => built[kind] !== wanted(kind),
    /** Puts the client of the credential to use behind its port. */
    apply: (kind: CredentialKind): void => {
      if (kind === "slack") hot.slack.swap(slack());
      built[kind] = wanted(kind);
    },
    appToken: (): string | null => credentials.primary("slack")?.secrets.appToken ?? null,
    /** The bot token of the first Slack credential that has one; it may have no user token beside it. */
    botToken: (): string | null => credentials.all().find((c) => c.kind === "slack" && c.secrets.botToken)?.secrets.botToken ?? null,
    has: (kind: CredentialKind): boolean => credentials.primary(kind) !== null,
  };
}
export type LivePorts = ReturnType<typeof livePorts>;

export async function buildLive(m: Machine): Promise<Pick<Machine, "settings" | "serviceCredentials" | "live" | "idempotency" | "gitCredentials" | "githubFence">> {
  const { config, db } = m;
  const serviceCredentials = new ServiceCredentials({ store: credentialFiles(config.credentialsDir), given: environmentCredentials(config), identify: identify(m.seams), mint: randomUUID });
  const settings = new Settings(pgSettings(db));
  await settings.open((area) => decided(serviceCredentials, area));
  const live = livePorts(serviceCredentials, { ...m.seams, picks: new PgGitHubPicks(db) });
  const gitCredentials = new GitCredentials({
    github: live.routed,
    // One stored under the environment's own id is a stored one: git is led to it as to any other.
    accounts: () => serviceCredentials.active("github").map((c) => ({ id: c.source === "env" ? c.id : `stored ${c.id}` })),
  });
  serviceCredentials.onChange(({ kind }) => (kind === "github" ? gitCredentials.accountsChanged() : undefined));
  return { settings, serviceCredentials, live, idempotency: new PgIdempotencyStore(db), gitCredentials, githubFence: new Fence() };
}
