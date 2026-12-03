// The settings and credentials, and the GitHub, Jira and Slack clients behind one stable port each. A credential stored, replaced or deleted over the API
// swaps the client behind its port with no restart; what the rest of the machine holds stays the same object. `hot-swap.ts` stops and starts the loops
// around a swap.
import { fixedSettings, machineValues, seedMachineValues, settleMachineValues } from "../../../../packages/application/src/projects/machine-settings.ts";
import { randomUUID } from "node:crypto";

import { createGitHub } from "../../../../packages/adapters/src/github/octokit.ts";
import { GitCredentials } from "../../../../packages/adapters/src/git/credential-socket.ts";
import { PgGitHubPicks } from "../../../../packages/adapters/src/persistence/github/github-picks.ts";
import { PgIdempotencyStore } from "../../../../packages/adapters/src/persistence/ops/idempotency-store.ts";
import { pgSettings } from "../../../../packages/adapters/src/persistence/projects/settings-store.ts";
import { boundFetch } from "../../../../packages/adapters/src/settings/bound-fetch.ts";
import { credentialFiles } from "../../../../packages/adapters/src/settings/credential-files.ts";
import { hostsOf, identify } from "../../../../packages/adapters/src/settings/identify.ts";
import { type GitHubAccountStore, type GitHubPicks, heardPicks, memoryPicks } from "../../../../packages/application/src/github/github-accounts.ts";
import { RoutedGitHub } from "../../../../packages/application/src/github/routed-github.ts";
import { Fence } from "../../../../packages/application/src/ops/fence.ts";
import { type ServiceCredential, ServiceCredentials, mainSecret } from "../../../../packages/application/src/projects/service-credentials.ts";
import { Settings } from "../../../../packages/application/src/projects/settings.ts";
import type { Config } from "../config.ts";
import { GITHUB_HOST, SLACK_HOST, hostOfSite } from "../../../../packages/domain/src/projects/credential-host.ts";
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
  const ran = (kind: CredentialKind): boolean => !credentials.all().some((c) => c.kind === kind && c.source === "store") && credentials.all().some((credential) => credential.kind === kind && credential.source !== "store" && Object.keys(credential.secrets).length > 0);
  if (area === "github" || area === "jira" || area === "slack") return ran(area) || null;
  if (area === "tickets") return ran("github") || ran("jira") || null;
  // The machine-wide values have no loop of their own to hold back: decided, and on, at the first boot.
  if (area === "machine") return true;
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
  // Every GitHub call goes as its repository's account (`RoutedGitHub`), read at the call: a credential that changes counts from the next one on.
  const accounts: GitHubAccountStore = {
    // One user is one account, whatever two credentials say so.
    list: () => credentials.active("github").filter((c) => c.problem?.code !== "identity_taken").map((c) => ({ id: c.id, host: c.host, login: (c.identity as { login?: string } | null)?.login ?? null, token: () => mainSecret(c)!, ...(c.formerIdentity && !c.identity ? { suspended: true } : {}) })),
  };
  const picks = heardPicks(options.picks ?? memoryPicks());
  /** What GitHub says of an account's token, kept on its credential; in fixed words, with nothing of the answer. */
  const note = (id: string, refused: boolean) => {
    const credential = credentials.all().find((c) => c.id === id);
    if (!credential || (refused ? credential.problem !== null : credential.problem?.code !== "unauthorized")) return;
    void credentials.note(credential, { problem: refused ? { code: "unauthorized", message: `${GITHUB_HOST} refused the token` } : null }).catch((error: unknown) => console.warn(`credentials: what ${GITHUB_HOST} said of ${id} was not kept`, error));
  };
  // Another user's token under an id: what was chosen for that id was chosen for somebody else, and is forgotten. A person chooses again.
  credentials.onChange(async ({ id, kind, identityChanged }) => {
    if (kind !== "github" || !identityChanged) return;
    console.warn(`credentials: ${id} holds another GitHub user's token than before: the repositories chosen for it are chosen for none now`);
    await picks.forget(id);
  });
  const routed = new RoutedGitHub({
    store: accounts,
    picks,
    refused: (id) => note(id, true),
    welcome: (id) => note(id, false),
    // GitHub's logs and release files are elsewhere, behind a redirect (`githubFetch`): read there without the token.
    connect: (token, alive) => createGitHub(token, boundFetch({ hosts: hostsOf({ kind: "github", host: GITHUB_HOST, cloudId: null }), redirects: "answer", ...(options.fetch ? { fetch: options.fetch } : {}) }), options.fetch ?? fetch, alive ? { alive } : {}),
  });
  /** Any account, site or workspace, its secret or its place in the order. */
  const all = (kind: CredentialKind): string => JSON.stringify(credentials.active(kind).map(clientOf));
  const built: Record<CredentialKind, string> = { github: all("github"), jira: all("jira"), slack: all("slack") };
  return {
    github: routed.github,
    routed,
    accounts,
    picks,
    /** Whether the loops still go by credentials that are not the ones there are. */
    stale: (kind: CredentialKind): boolean => built[kind] !== all(kind),
    /** The loops begin again with the credentials as they are. */
    apply: (kind: CredentialKind): void => {
      built[kind] = all(kind);
    },
    has: (kind: CredentialKind): boolean => credentials.primary(kind) !== null,
  };
}
export type LivePorts = ReturnType<typeof livePorts>;

export async function buildLive(m: Machine): Promise<Pick<Machine, "settings" | "serviceCredentials" | "live" | "idempotency" | "gitCredentials" | "githubFence">> {
  const { config, db } = m;
  const serviceCredentials = new ServiceCredentials({ store: credentialFiles(config.credentialsDir), given: environmentCredentials(config), identify: identify(m.seams), mint: randomUUID });
  const settings = new Settings(pgSettings(db));
  await settings.open((area) => decided(serviceCredentials, area));
  // settings/machine: the environment's values copied once as the first ones, then the database's laid over the config before anything is built from it,
  // and again at each change (the parts built with a value listen to the area themselves).
  let machineProblem: string | null = null;
  settings.define("machine", { ...machineValues, fixed: () => [...fixedSettings(config), ...(machineProblem ? [{ name: "settings/machine", value: machineProblem, restart: true as const }] : [])] });
  if (await seedMachineValues(settings.port("machine"), config)) console.log("settings/machine: the environment's machine-wide values copied as the first ones; they are set from Luna now");
  const applyStored = async (): Promise<void> => {
    machineProblem = settleMachineValues(config, await settings.port("machine").raw!());
    if (machineProblem) console.warn(`settings/machine: ${machineProblem}`);
  };
  await applyStored();
  settings.onChange(({ area }) => (area === "machine" ? applyStored() : undefined));
  const live = livePorts(serviceCredentials, { ...m.seams, picks: new PgGitHubPicks(db) });
  const gitCredentials = new GitCredentials({
    github: live.routed,
    // Any GitHub credential, one with no secret included: git is answered here, and stopped where no account is chosen.
    accounts: () => serviceCredentials.all().filter((c) => c.kind === "github").map((c) => ({ id: c.id })),
    deleted: () => serviceCredentials.deleted("github"),
  });
  serviceCredentials.onChange(({ kind }) => (kind === "github" ? gitCredentials.accountsChanged() : undefined));
  return { settings, serviceCredentials, live, idempotency: new PgIdempotencyStore(db), gitCredentials, githubFence: new Fence() };
}
