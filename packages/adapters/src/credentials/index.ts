// One credential loader per runtime, and the engine → loader map. A stage gets only its own
// engine's credential: a Claude stage never sees the Codex login, an eve stage never the Claude token.
import { type CredentialOwner, type EngineId, credentialOwner } from "@hardness/contracts";

import { claudeCredentials } from "./claude.ts";
import { codexCredentials } from "./codex.ts";
import type { CredentialLoader, CredentialOptions } from "./credential.ts";
import { jevCredentials } from "./jev.ts";
import { openaiCredentials } from "./openai.ts";
import type { Credentials, CredentialsPort } from "@hardness/application/shared";

export type { CredentialLoader, CredentialOptions } from "./credential.ts";
export { noCredential } from "./credential.ts";
export { removeStaleCodexTemps } from "./codex.ts";

/** The loader for what `engine` needs: Claude's token, the Codex login, an OpenAI key or the Jev credential. */
export function credentialsFor(engine: EngineId, opts: CredentialOptions = {}): CredentialLoader {
  const loaders: Record<CredentialOwner, (opts: CredentialOptions) => CredentialLoader> = {
    claude: claudeCredentials,
    codex: codexCredentials,
    openai: openaiCredentials,
    typesafe: jevCredentials,
  };
  return loaders[credentialOwner(engine)](opts);
}

export function machineCredentials(opts: CredentialOptions = {}): Credentials {
  return {
    check: (engine) => credentialsFor(engine, opts).check(),
    prepare: (engine, runDir, wait) => credentialsFor(engine, opts).prepare(runDir, wait),
  };
}

/** The same variables for every engine, nothing to release: tests and the sandbox smoke. */
export function fixedCredentials(env: Record<string, string>): Credentials {
  return {
    check: () => Promise.resolve({ available: true }),
    prepare: () => Promise.resolve({ env: { ...env }, mounts: [], release: async () => {} }),
  };
}

export * from "./claude.ts";
export * from "./codex.ts";
export * from "./credential.ts";
export * from "./jev.ts";
export * from "./openai.ts";
export * from "./project-secrets.ts";
export * from "./repo-secrets.ts";

/** The machine's credentials with the defaults (its own environment and home), as the port the use cases are given. The composition root replaces it with the configured one (`machineCredentials({ engineRelay, … })`). */
export const credentialsPort: CredentialsPort = machineCredentials();
