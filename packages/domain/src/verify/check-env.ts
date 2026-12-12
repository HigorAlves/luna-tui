// What a repository's own command inherits from the machine's environment: never a credential of the machine's. The sandbox already hands a check
// nothing but HARDNESS_* and the git identity (`sandboxExecutor`); this holds whatever runs the command, a test's fake or a host fallback included.
/** Names that carry a secret, or reach one: tokens, keys and passwords, the database address, the ssh agent, and the socket git's credential helper asks. */
const SECRET = /TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|CREDENTIAL|^DATABASE_URL$|^SSH_AUTH_SOCK$|^SSH_ASKPASS$|^GIT_ASKPASS$/i;
/** The machine's own git settings by environment: they name its credential helper. */
const GIT_CONFIG = /^GIT_CONFIG_(COUNT|KEY_\d+|VALUE_\d+|PARAMETERS)$/;

/** The variable that tells a check the commit the card's change starts from. Luna names no tool: each repository scopes its own command by it (an affected-only run, a changed-files filter). */
export const BASE_SHA_ENV = "LUNA_BASE_SHA";

/** `LUNA_BASE_SHA` for a check, or nothing when the base is not known: a command can test `-n "$LUNA_BASE_SHA"`. Pass it as part of `checkEnv`'s second argument. */
export function baseShaEnv(sha: string | null | undefined): NodeJS.ProcessEnv {
  return sha ? { [BASE_SHA_ENV]: sha } : {};
}

/** `base` (the machine's environment) with no credential in it, then what the check itself adds. The base commit is never inherited: only `baseShaEnv` sets it. */
export function checkEnv(base: NodeJS.ProcessEnv, add: NodeJS.ProcessEnv = {}): NodeJS.ProcessEnv {
  return { ...Object.fromEntries(Object.entries(base).filter(([name]) => name !== BASE_SHA_ENV && !SECRET.test(name) && !GIT_CONFIG.test(name))), ...add };
}
