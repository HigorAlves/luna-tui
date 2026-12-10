// The errors a sandbox step throws when the environment, not the change, is what failed, as the `env_broken` escalation detail every stage
// gives (step `install`, `secrets`, `network` or `guard`). One place, so the sweep, Verify and the agent path name the same steps.
import { SecretsMissingError } from "@application/shared/ports/sandbox.ts";
import { RuntimeUnavailableError } from "@application/shared/ports/sandbox.ts";
import { SeccompUnavailableError } from "@application/shared/ports/sandbox.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import { GuardStartError } from "@application/shared/ports/sandbox.ts";
import { InstallFailedError } from "@application/sandbox/install.ts";

/** The escalation detail when git resolves no `user.name` and `user.email` for a repository: a suite that commits in a scratch repo, and the machine's own commits, would fail as nobody. Verify and the sweep give the same one. */
export function noIdentityDetail(where: string): Record<string, unknown> {
  return {
    escalation: "env_broken",
    envBroken: true,
    step: "checks",
    reason: `git has no identity for ${where}: set user.name and user.email (git config) so checks and commits run as you`,
    options: ["git config user.name / user.email in the repo or globally, then approve"],
  };
}

/** The escalation detail for such an error; null for any other error (the caller rethrows it). */
export function envBrokenDetail(error: unknown): Record<string, unknown> | null {
  if (error instanceof InstallFailedError || error instanceof SecretsMissingError) return error.detail;
  if (error instanceof EgressUnsupportedError) return { escalation: "env_broken", envBroken: true, step: "network", reason: error.message, options: ["install Docker Engine 28.0 or newer, or set MACHINE_EGRESS=off on the machine to run without the allow-list, then resume"] };
  // A stage that is meant to be guarded never runs without its guard. The way out is to fix the guard or to turn it off in the machine's policy, then resume.
  if (error instanceof GuardStartError) return { escalation: "env_broken", envBroken: true, step: "guard", reason: error.message, options: ["build the guard image (pnpm images) and check that Docker can start it, or set guard.trusted and guard.untrusted to off in the machine's sandbox policy (MACHINE_SANDBOX_POLICY), then resume"] };
  if (error instanceof SeccompUnavailableError) return seccompDetail(error);
  if (error instanceof RuntimeUnavailableError) return { escalation: "env_broken", envBroken: true, step: "runtime", reason: error.message, options: ["install the runtime on the Docker daemon (gVisor: runsc), or set runtime.untrusted and runtime.default back to runc in the machine's sandbox policy, then resume"] };
  return null;
}

/** The daemon has no seccomp filter: no stage runs on it. */
export const seccompDetail = (error: SeccompUnavailableError): Record<string, unknown> => ({ escalation: "env_broken", envBroken: true, step: "seccomp", reason: error.message, options: ["run Docker with its default seccomp profile (seccomp built in and not set to unconfined), then resume"] });
