// The GitHub, Jira and Slack credentials: what is stored, what the environment or a legacy file gives, and which of them is used. A secret goes in
// through `create` and `replace`, and out only to the adapter built for its host and to the redactor; every view of one holds four characters at most.
// The store comes before the environment, which comes before a legacy file: a stored credential of a kind, with a secret or without one, blocks what the
// environment gives of that kind, and a deleted one leaves a tombstone that does the same.
import type { CredentialIdentity, CredentialInput, CredentialKind, CredentialProblem, CredentialReplace, CredentialTest, CredentialView } from "@hardness/contracts";

import { GITHUB_HOST, SLACK_HOST, githubHost, hostOfSite, jiraSite } from "@hardness/domain/projects";

export type Secrets = Partial<Record<"token" | "userToken" | "appToken" | "botToken", string>>;

export interface ServiceCredential {
  id: string;
  kind: CredentialKind;
  source: "store" | "env" | "file";
  /** The one host the secrets are sent to. */
  host: string;
  secrets: Secrets;
  /** Jira's own: the site's address, the account's email, the cloud id of a scoped token. */
  site: string | null;
  email: string | null;
  cloudId: string | null;
  expiresAt: string | null;
  identity: CredentialIdentity | null;
  /** Who held the id before its secret was replaced, until the new one is known: another user under the same id is said. */
  formerIdentity?: CredentialIdentity | null;
  scopes: string[] | null;
  problem: CredentialProblem | null;
  createdAt: string | null;
  updatedAt: string | null;
}

/** Where stored credentials are kept (`packages/adapters/src/settings/credential-files.ts`). */
export interface CredentialStore {
  load(): { credentials: ServiceCredential[]; tombstones: string[] };
  save(credential: ServiceCredential): void;
  /** Removes it; one that a tombstone names can come from nowhere again. */
  remove(id: string): void;
  bury(id: string): void;
  unbury(id: string): void;
}

/** Asks the service who a credential belongs to. Rejects with a `CredentialRefused`. */
export type Identify = (credential: ServiceCredential) => Promise<{ identity: CredentialIdentity; scopes: string[] | null; expiresAt: string | null }>;

export class CredentialRefused extends Error {
  constructor(
    readonly code: Exclude<CredentialProblem["code"], "identity_taken">,
    message: string,
  ) {
    super(message);
  }
}
/** 404. */
export class NoCredential extends Error {
  constructor() {
    super("no credential by that id");
  }
}
/** 400: a PUT that names another kind. */
export class CredentialKindError extends Error {
  constructor(kind: CredentialKind) {
    super(`this credential is of the kind ${kind}, which a PUT cannot change`);
  }
}
/** 409 `no_secret`. */
export class NoSecretError extends Error {
  constructor() {
    super("no secret is stored under this id");
  }
}
/** 409 `identity_taken`. */
export class IdentityTakenError extends Error {}

/** A secret shorter than this shows none of itself. */
const LAST4_MIN = 16;
const MAIN_SECRET: Record<CredentialKind, keyof Secrets> = { github: "token", jira: "token", slack: "userToken" };

export const mainSecret = (credential: Pick<ServiceCredential, "kind" | "secrets">): string | null => credential.secrets[MAIN_SECRET[credential.kind]] ?? null;

/** What names an account, a site or a workspace: two credentials of a kind never hold the same. */
export function identityKey(kind: CredentialKind, identity: CredentialIdentity): string {
  if (kind === "github") return String((identity as { id: number }).id);
  return kind === "jira" ? (identity as { site: string }).site : (identity as { teamId: string }).teamId;
}

export function viewOf(credential: ServiceCredential): CredentialView {
  const secret = mainSecret(credential);
  return {
    id: credential.id,
    kind: credential.kind,
    set: secret !== null,
    last4: secret !== null && secret.length >= LAST4_MIN ? secret.slice(-4) : null,
    source: credential.source,
    host: credential.host,
    identity: credential.identity,
    scopes: credential.kind === "jira" ? null : credential.scopes,
    updatedAt: credential.updatedAt,
    problem: credential.problem,
  };
}

export interface ServiceCredentialsOptions {
  store: CredentialStore;
  /** What the environment and the legacy files give, read at boot; their ids are fixed (`env-github`). */
  given?: ServiceCredential[];
  identify: Identify;
  /** A new id; means nothing. */
  mint: () => string;
  now?: () => Date;
}

/** `identityChanged`: the id holds another user's secret than before, so what was chosen for it was chosen for somebody else. */
type Listener = (change: { id: string; kind: CredentialKind; identityChanged?: true }) => void | Promise<void>;

const ENV_GITHUB = "env-github";
const FALLBACK_IDS = (kind: CredentialKind): string[] => [`env-${kind}`, `file-${kind}`];

export class ServiceCredentials {
  private readonly stored = new Map<string, ServiceCredential>();
  private readonly given = new Map<string, ServiceCredential>();
  private readonly buried: Set<string>;
  private readonly listeners = new Set<Listener>();
  /** Every secret this process has held: one that was replaced or deleted may still be in a log's text. */
  private readonly known = new Map<string, string>();
  /** The ids found to hold another user than before, to be told with their change. */
  private readonly otherUser = new Set<string>();
  /** Being asked about now. */
  private readonly filling = new Set<ServiceCredential>();
  private readonly now: () => Date;
  private tail: Promise<unknown> = Promise.resolve();

  constructor(private readonly options: ServiceCredentialsOptions) {
    this.now = options.now ?? (() => new Date());
    const { credentials, tombstones } = options.store.load();
    this.buried = new Set(tombstones);
    for (const credential of credentials) this.stored.set(credential.id, credential);
    for (const credential of options.given ?? []) this.given.set(credential.id, credential);
    for (const credential of [...this.stored.values(), ...this.given.values()]) this.learn(credential);
  }

  /** Called after each change of a credential: a new secret, a cleared or deleted one, and what was learned of it (its identity, a problem). It may ask the
   *  credentials again: the change is over by then. */
  onChange(listener: Listener): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  /** The stored ones by age, then the environment's, then the legacy files'. Of Jira and Slack only the first source that has any; GitHub's of the environment is
   *  one more account and stays beside the stored ones, until its own PUT or its own delete: a first stored account would otherwise take every repository over. */
  all(): ServiceCredential[] {
    const stored = [...this.stored.values()].sort((a, b) => (a.createdAt ?? "").localeCompare(b.createdAt ?? "") || a.id.localeCompare(b.id));
    const kinds = new Set(stored.map((credential) => credential.kind));
    const rest = [...this.given.values()].filter((credential) => !this.stored.has(credential.id) && !this.buried.has(credential.id) && (!kinds.has(credential.kind) || credential.id === ENV_GITHUB));
    return [...stored, ...rest.filter((c) => c.source === "env"), ...rest.filter((c) => c.source === "file")];
  }

  list(): CredentialView[] {
    return this.all().map(viewOf);
  }

  /** The ones of a kind with a secret, the one to use first. */
  active(kind: CredentialKind): ServiceCredential[] {
    return this.all().filter((credential) => credential.kind === kind && mainSecret(credential) !== null);
  }

  primary(kind: CredentialKind): ServiceCredential | null {
    return this.active(kind)[0] ?? null;
  }

  /** Whether a credential of the kind was deleted and stays so (its tombstone). */
  deleted(kind: CredentialKind): boolean {
    return FALLBACK_IDS(kind).some((id) => this.buried.has(id));
  }

  /** Every secret known, for the redactor. */
  secrets(): Record<string, string> {
    return Object.fromEntries([...this.known].map(([value, name]) => [name, value]));
  }

  async create(input: CredentialInput): Promise<CredentialView> {
    return this.told(async () => {
      const at = this.now().toISOString();
      const id = this.options.mint();
      return this.keep({ ...merged({ ...blank(id, input.kind), createdAt: at }, input), updatedAt: at });
    });
  }

  async replace(id: string, input: CredentialReplace): Promise<CredentialView> {
    return this.told(async () => {
      // A fixed id of the environment is known though another stored credential blocks it, or it was deleted.
      const kind = (this.find(id) ?? this.given.get(id))?.kind;
      if (!kind) throw new NoCredential();
      if (kind !== input.kind) throw new CredentialKindError(kind);
      const before = this.find(id) ?? blank(id, kind);
      const at = this.now().toISOString();
      return this.keep({ ...merged(before, input), source: "store", createdAt: before.createdAt ?? at, updatedAt: at });
    });
  }

  async remove(id: string): Promise<void> {
    await this.told(async () => {
      const credential = this.find(id);
      if (!credential) throw new NoCredential();
      // The tombstones come first: a stop between the two leaves the credential stored and in use, and the environment out of its place either way. They
      // are written though the environment gives nothing now: it may tomorrow.
      const another = [...this.stored.values()].some((other) => other.kind === credential.kind && other.id !== id);
      // The environment's GitHub account was in use beside this one: it takes nobody's place, and its own delete is what ends it.
      const beside = (fixed: string) => fixed === ENV_GITHUB && this.given.has(fixed);
      for (const fixed of FALLBACK_IDS(credential.kind)) if (fixed === id || (!another && !this.buried.has(fixed) && !beside(fixed))) this.bury(fixed);
      this.options.store.remove(id);
      this.stored.delete(id);
      return [credential, undefined];
    });
  }

  async test(id: string): Promise<CredentialTest> {
    const credential = this.find(id);
    if (!credential) throw new NoCredential();
    if (mainSecret(credential) === null) throw new NoSecretError();
    let found: Awaited<ReturnType<Identify>>;
    try {
      found = await this.options.identify(credential);
    } catch (error) {
      const problem = problemOf(error, (text) => this.redact(text));
      await this.note(credential, { problem });
      return { ok: false, error: problem.code, message: problem.message };
    }
    const taken = await this.told(async () => [credential, this.learned(credential, found)]);
    if (taken) throw new IdentityTakenError(taken);
    return { ok: true, identity: found.identity, scopes: found.scopes, expiresAt: found.expiresAt ?? credential.expiresAt };
  }

  /** Asks who the credentials in use belong to, when nobody has: every GitHub account, since what one of them writes is the machine's own, and the first of
   *  another kind. Once for a secret, unless the service could not be reached, and then `again` is worth a try later and nothing is kept of it. Never throws. */
  async fill(kind: CredentialKind): Promise<"done" | "again"> {
    const used = kind === "github" ? this.active(kind) : this.active(kind).slice(0, 1);
    const said = await Promise.all(used.map((credential) => this.fillOne(credential)));
    return said.includes("again") ? "again" : "done";
  }

  private async fillOne(credential: ServiceCredential): Promise<"done" | "again"> {
    if (credential.identity !== null || credential.problem !== null || this.filling.has(credential)) return "done";
    this.filling.add(credential);
    try {
      const found = await this.options.identify(credential).catch((error: unknown) => problemOf(error, (text) => this.redact(text)));
      if ("code" in found && (found.code === "unreachable" || found.code === "rate_limited")) return "again";
      await this.told(async () => {
        if ("identity" in found) this.learned(credential, found);
        else this.write(credential, { problem: found });
        return [credential, undefined];
      });
      return "done";
    } finally {
      this.filling.delete(credential);
    }
  }

  /** A first call told who a credential belongs to. Nothing is kept once another holds that identity, or when the secret has changed since. */
  async noteIdentity(credential: ServiceCredential, identity: CredentialIdentity): Promise<void> {
    await this.told(async () => [credential, void this.learned(credential, { identity, scopes: credential.scopes, expiresAt: null })]);
  }

  /** A call was refused, or went well again (null). */
  async note(credential: ServiceCredential, patch: { problem: CredentialProblem | null }): Promise<void> {
    await this.told(async () => [credential, this.write(credential, patch)]);
  }

  /** Keeps what a service said of a credential; the sentence to answer when another one has that identity, else null. */
  private learned(credential: ServiceCredential, found: Awaited<ReturnType<Identify>>): string | null {
    let taken = this.takenBy(credential, found.identity);
    // A stored account of the environment's own user is that user: the stored one is theirs to change, so it has the identity and the two are not two to choose from.
    if (taken?.id === ENV_GITHUB && taken.source === "env" && credential.source === "store") {
      this.write(taken, { identity: null, problem: { code: "identity_taken", message: `the credential ${credential.id} has this account` } });
      taken = null;
    }
    if (taken) {
      const message = `the credential ${taken.id} already has this ${credential.kind === "github" ? "account" : credential.kind === "jira" ? "site" : "workspace"}`;
      this.write(credential, { identity: null, problem: { code: "identity_taken", message } });
      return message;
    }
    const former = this.find(credential.id)?.formerIdentity ?? null;
    if (former && identityKey(credential.kind, former) !== identityKey(credential.kind, found.identity)) this.otherUser.add(credential.id);
    this.write(credential, { identity: found.identity, scopes: found.scopes, problem: null, formerIdentity: null, ...(found.expiresAt ? { expiresAt: found.expiresAt } : {}) });
    return null;
  }

  private find(id: string): ServiceCredential | null {
    return this.all().find((credential) => credential.id === id) ?? null;
  }

  private takenBy(credential: ServiceCredential, identity: CredentialIdentity): ServiceCredential | null {
    const key = identityKey(credential.kind, identity);
    return this.all().find((other) => other.id !== credential.id && other.kind === credential.kind && other.identity !== null && identityKey(other.kind, other.identity) === key) ?? null;
  }

  /** What was learned about a credential, unless its secret or its host is another by now. */
  private write(credential: ServiceCredential, patch: Partial<Pick<ServiceCredential, "identity" | "scopes" | "problem" | "expiresAt" | "formerIdentity">>): void {
    const now = this.find(credential.id);
    if (!now || now.host !== credential.host || mainSecret(now) !== mainSecret(credential)) return;
    const next = { ...now, ...patch };
    if (now.source === "store") {
      this.options.store.save(next);
      this.stored.set(next.id, next);
    } else this.given.set(next.id, next);
  }

  private keep(credential: ServiceCredential): [ServiceCredential, CredentialView] {
    this.learn(credential);
    this.options.store.save(credential);
    this.stored.set(credential.id, credential);
    if (this.buried.delete(credential.id)) this.options.store.unbury(credential.id);
    return [credential, viewOf(credential)];
  }

  private bury(id: string): void {
    this.options.store.bury(id);
    this.buried.add(id);
  }

  private learn(credential: ServiceCredential): void {
    for (const [name, value] of Object.entries(credential.secrets)) if (value && !this.known.has(value)) this.known.set(value, `CREDENTIAL_${this.known.size + 1}_${name.toUpperCase()}`);
  }

  private redact(text: string): string {
    let out = text;
    for (const value of this.known.keys()) out = out.split(value).join("[redacted]");
    return out;
  }

  private async tell(credential: ServiceCredential): Promise<void> {
    const other = this.otherUser.delete(credential.id);
    for (const listener of this.listeners) {
      try {
        await listener({ id: credential.id, kind: credential.kind, ...(other ? { identityChanged: true as const } : {}) });
      } catch (error) {
        console.error(`credentials: a listener failed on ${credential.kind}`, error instanceof Error ? this.redact(error.message) : "");
      }
    }
  }

  /** One change, in line, and then told: the listeners run once it is over, so one that asks the credentials again does not wait for itself. */
  private async told<T>(change: () => Promise<[ServiceCredential, T]>): Promise<T> {
    const [credential, answer] = await this.inLine(change);
    await this.tell(credential);
    return answer;
  }

  /** One change after another: a test that ends during a PUT writes before or after it, never over it. */
  private inLine<T>(work: () => Promise<T>): Promise<T> {
    const run = this.tail.then(work, work);
    this.tail = run.catch(() => {});
    return run;
  }
}

function blank(id: string, kind: CredentialKind): ServiceCredential {
  return { id, kind, source: "store", host: kind === "github" ? GITHUB_HOST : kind === "slack" ? SLACK_HOST : "", secrets: {}, site: null, email: null, cloudId: null, expiresAt: null, identity: null, scopes: null, problem: null, createdAt: null, updatedAt: null };
}

/** The credential with a body over it. A host that changes with no new secret clears the secrets: nothing typed before is sent to the new one. */
function merged(before: ServiceCredential, input: CredentialInput | CredentialReplace): ServiceCredential {
  const next = { ...before, secrets: { ...before.secrets } };
  if (input.kind === "github") next.host = githubHost(input.host);
  if (input.kind === "jira") {
    next.site = jiraSite(input.site);
    next.host = hostOfSite(next.site);
    next.email = input.email;
    if (input.cloudId !== undefined) next.cloudId = input.cloudId;
    if (input.expiresAt !== undefined) next.expiresAt = input.expiresAt;
  }
  const given = secretsOf(input);
  const main = given[MAIN_SECRET[input.kind]];
  const hostMoved = before.host !== "" && before.host !== next.host;
  // Another Slack user token may be of another workspace: the two tokens beside it were of the one before.
  if (hostMoved || (input.kind === "slack" && main !== undefined)) next.secrets = {};
  for (const [name, value] of Object.entries(given) as Array<[keyof Secrets, string | null | undefined]>) {
    if (value === null) delete next.secrets[name];
    else if (value !== undefined) next.secrets[name] = value;
  }
  // Another secret, host or account: what was known about the old one says nothing of it.
  if (main !== undefined || hostMoved || before.email !== next.email || before.cloudId !== next.cloudId) {
    next.formerIdentity = before.identity ?? before.formerIdentity ?? null;
    next.identity = null;
    next.scopes = null;
    next.problem = null;
    // The expiry was the old token's, unless one came with the new.
    if (main !== undefined && (input.kind !== "jira" || input.expiresAt === undefined)) next.expiresAt = null;
  }
  return next;
}

function secretsOf(input: CredentialInput | CredentialReplace): Partial<Record<keyof Secrets, string | null | undefined>> {
  return input.kind === "slack" ? { userToken: input.userToken, appToken: input.appToken, botToken: input.botToken } : { token: input.token };
}

function problemOf(error: unknown, redact: (text: string) => string): CredentialProblem & { code: Exclude<CredentialProblem["code"], "identity_taken"> } {
  if (error instanceof CredentialRefused) return { code: error.code, message: redact(error.message) };
  return { code: "unreachable", message: redact(error instanceof Error ? error.message : String(error)) };
}
