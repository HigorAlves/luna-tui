// What a repository's own command inherits from the machine's environment: never a credential of the machine's. The sandbox already hands a check
// nothing but HARDNESS_* and the git identity (`sandboxExecutor`); this holds whatever runs the command, a test's fake or a host fallback included.
/** Names that carry a secret, or reach one: tokens, keys and passwords, the database address, the ssh agent, and the socket git's credential helper asks. */
const SECRET = /TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|CREDENTIAL|^DATABASE_URL$|^SSH_AUTH_SOCK$|^SSH_ASKPASS$|^GIT_ASKPASS$/i;
/** The machine's own git settings by environment: they name its credential helper. */
const GIT_CONFIG = /^GIT_CONFIG_(COUNT|KEY_\d+|VALUE_\d+|PARAMETERS)$/;

/** `base` (the machine's environment) with no credential in it, then what the check itself adds. */
export function checkEnv(base: NodeJS.ProcessEnv, add: NodeJS.ProcessEnv = {}): NodeJS.ProcessEnv {
  return { ...Object.fromEntries(Object.entries(base).filter(([name]) => !SECRET.test(name) && !GIT_CONFIG.test(name))), ...add };
}
