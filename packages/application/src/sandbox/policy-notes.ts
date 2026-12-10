import type { MachinePolicy } from "@hardness/contracts";

/**
 * The policy keys that are set but do nothing, and a startup warning for each.
 * `bash_sandbox: on` has no effect, because the nested Bash sandbox was not built (RFC 0009).
 * A guard the policy asks for has no effect while the engine relay is off. The guard sits in front of the relay, so it needs the relay and the egress proxy.
 */
export function sandboxPolicyNotes(policy: MachinePolicy, runtime: { relay: boolean } = { relay: true }): { notInForce: string[]; warnings: string[] } {
  const notInForce: string[] = [];
  const warnings: string[] = [];
  if (policy.bash_sandbox === "on") {
    notInForce.push("bash_sandbox");
    warnings.push("sandbox policy: bash_sandbox is on, but the nested Bash sandbox was not built (RFC 0009), so it has no effect");
  }
  if (!runtime.relay && (policy.guard.trusted !== "off" || policy.guard.untrusted !== "off")) {
    const note = "guard: needs the engine relay and the egress proxy; both must be on";
    notInForce.push(note);
    warnings.push(`sandbox policy: ${note}`);
  }
  return { notInForce, warnings };
}
