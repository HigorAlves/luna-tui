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

/** Why the repository's image is the one it is, as `repoImages.toolchainCheck` reports it. */
export interface ToolchainStop {
  stop: string[];
  why: "no_base" | "pending" | "refused" | "build_failed" | "own_base";
  base?: string;
  reason?: string;
}

/** The escalation detail when the image lacks a toolchain the project's settings want. It names the settings, not luna.yaml: the file is imported once, and an edit to it changes nothing after. */
export function toolchainDetail(check: ToolchainStop): Record<string, unknown> {
  const lines = check.stop.join("; ");
  const base = check.base ?? "";
  const reason =
    check.why === "no_base"
      ? `the repository runs on the machine's image: no sandbox.image.base, and no devcontainer image or approved Dockerfile on its default branch. ${lines}`
      : check.why === "pending"
        ? `the base ${base} waits for approval, so the repository runs on the machine's image. ${lines}`
        : check.why === "own_base"
          ? `the base ${base} does not have the toolchains the settings want. ${lines}`
          : `the base ${base} could not be used (${check.reason ?? "no reason given"}), so the repository runs on the machine's image. ${lines}`;
  return {
    escalation: "env_broken",
    envBroken: true,
    step: "toolchain",
    reason,
    options: [
      "add a devcontainer (or sandbox.image.base) whose image has the tool, merge it, then resume",
      ...(check.why === "pending" ? ["approve the base on the board (A), then resume"] : []),
      "change toolchains in the project's settings (Luna: Machine → Projects), then resume",
    ],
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
