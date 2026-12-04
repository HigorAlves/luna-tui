// The port to the machine's credentials: what a stage gets of its engine's login, and the errors for a login that is missing or held.
// The adapter is `adapters/credentials`, which has one loader per runtime.
import type { EngineId } from "@hardness/contracts";

/** A host path mounted into the stage container. */
export interface CredentialMount {
  host: string;
  container: string;
  readOnly: boolean;
}

/** The Claude credential kept outside the stage: the real value is a file the egress proxy reads, and the stage holds `placeholder` in its place. */
export interface EngineRelay {
  /** `oauth` is a subscription token (`authorization: Bearer`), `api-key` an API key (`x-api-key`). */
  kind: "oauth" | "api-key";
  /** What the stage holds instead of the credential, of the same kind. */
  placeholder: string;
  /** The host path of the real credential (0444, in a 0700 folder under the run folder); the proxy mounts that file alone, read-only. */
  file: string;
  /** The host path of a second 0444 file holding `{"kind","placeholder"}`, mounted into the proxy beside the credential: the placeholder never goes on the proxy's command line, where `/proc/<pid>/cmdline` shows it. */
  metaFile: string;
}

/** What one run gets. */
export interface RunCredential {
  /** Passed to the container by name; the values ride in docker's own environment. */
  env: Record<string, string>;
  mounts: CredentialMount[];
  /** Set when the credential stays outside the stage; `env` then holds the placeholder. */
  relay?: EngineRelay;
  /** Called once the container is gone, whatever its outcome. */
  release(): Promise<void>;
}

/** How long a run may wait for a credential another run holds (the Codex login, one run at a
 *  time), and how it hears that it is waiting. */
export interface PrepareWait {
  /** Gives up waiting when aborted. */
  signal?: AbortSignal;
  /** Gives up waiting after this long; absent, waits as long as it takes. */
  timeoutMs?: number;
  /** Called once when the run has to wait, with a line saying why. */
  onWait?: (note: string) => void;
}

/** Whether an engine can run here. Unavailable with a `code` means the machine holds it back
 *  (a runtime turned off, a monthly cap reached) though its credential may be present. */
export type Availability = { available: true } | { available: false; reason: string; code?: "disabled" | "budget" };

export class NoCredentialError extends Error {
  constructor(reason: string) {
    super(reason);
    this.name = "NoCredentialError";
  }
}

/** Another run held the credential for longer than this one could wait, or the wait was aborted. */
export class CredentialWaitError extends Error {
  constructor(reason: string) {
    super(reason);
    this.name = "CredentialWaitError";
  }
}

export interface CheckScope {
  repo?: string | null;
}

/** The machine's credentials by engine, as the stage runners and `GET /engines` use them. */
export interface Credentials {
  /** `scope.repo`: the repo the run is for, when the machine holds engines back per repo (its monthly caps). */
  check(engine: EngineId, scope?: CheckScope): Promise<Availability>;
  /** Waits, within `wait`, while another run holds a credential only one run may use at a time (the Codex login). */
  prepare(engine: EngineId, runDir: string, wait?: PrepareWait): Promise<RunCredential>;
}

/** The port is the `Credentials` interface: the machine's credentials by engine. */
export type CredentialsPort = Credentials;
