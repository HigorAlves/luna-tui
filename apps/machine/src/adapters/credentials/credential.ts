// What every runtime's credential loader gives a stage: environment variables and mounts, and a
// release once the container is gone. A value only ever travels in the docker process's
// environment or a file under the run's own folder; it is never logged, nor answered by `check`.
import { readFile } from "node:fs/promises";
import { join } from "node:path";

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

export interface CredentialLoader {
  /** Whether this machine has the credential, and if not, what is missing. Never the value. */
  check(): Promise<Availability>;
  /** The credential one run gets, prepared under its run folder. Rejects with `NoCredentialError`
   *  when missing, and `CredentialWaitError` when another run held it past `wait`'s timeout. */
  prepare(runDir: string, wait?: PrepareWait): Promise<RunCredential>;
}

export interface CredentialOptions {
  /** Defaults to the machine's own environment. */
  env?: NodeJS.ProcessEnv;
  /** Keep the Claude credential outside the stage, behind the egress proxy's relay (`MACHINE_ENGINE_RELAY`). Default off: the value is the stage's, as before. */
  engineRelay?: boolean;
  /** Where `~/.config/hardness` and `~/.codex` are; defaults to the machine user's home. */
  home?: string;
  /** The engines' folder of the machine's credential store (`engineStore`), read before the environment; absent, there is none. The files have the names they have in `~/.config/hardness`. */
  store?: string;
  /** One line per notable event (a refreshed token written back, or not); defaults to console.log. */
  log?: (line: string) => void;
}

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

/** The loader with nothing behind it: `check` says why, `prepare` refuses with the same reason. */
export function noCredential(reason: string): CredentialLoader {
  return {
    check: () => Promise.resolve({ available: false, reason }),
    prepare: () => Promise.reject(new NoCredentialError(reason)),
  };
}

/** `~/.config/hardness` under `home`: the machine's own secrets folder. */
export const secretsDir = (home: string): string => join(home, ".config", "hardness");

/** The engines' keys in the credential store. */
export const engineStore = (credentialsDir: string): string => join(credentialsDir, "engines");

/** A secret file's content with whitespace removed (tokens never hold any; a copy from a terminal can wrap them), or null. */
export async function secretFile(dir: string, file: string): Promise<string | null> {
  try {
    const value = (await readFile(join(dir, file), "utf8")).replace(/\s+/g, "");
    return value || null;
  } catch {
    return null;
  }
}

/** An API key from the credential store, else an environment variable, else a file in the secrets folder; it reaches the container as that variable. */
export function apiKeyCredentials(key: { name: string; file: string; what: string }, opts: { env: NodeJS.ProcessEnv; home: string; store?: string | undefined }): CredentialLoader {
  const load = async (): Promise<string | null> => (opts.store ? await secretFile(opts.store, key.file) : null) || opts.env[key.name] || (await secretFile(secretsDir(opts.home), key.file));
  const missing = `no ${key.what}: set ${key.name} or put it in ~/.config/hardness/${key.file}`;
  return {
    async check() {
      return (await load()) ? { available: true } : { available: false, reason: missing };
    },
    async prepare() {
      const value = await load();
      if (!value) throw new NoCredentialError(missing);
      return { env: { [key.name]: value }, mounts: [], release: async () => {} };
    },
  };
}
