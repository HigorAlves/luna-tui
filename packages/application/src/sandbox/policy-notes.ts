import type { MachinePolicy } from "@hardness/contracts";

/**
 * The policy keys that are set but do nothing, and a startup warning for each.
 * `bash_sandbox: on` has no effect, because the nested Bash sandbox was not built (RFC 0009).
 * SafeAgents' guard has no effect while the engine relay is off. It sits in front of the relay, so it needs the relay and the egress proxy.
 * The factory's tool-call guard does not use the relay: it runs on every engine, so it is never listed here.
 */
export function sandboxPolicyNotes(policy: MachinePolicy, runtime: { relay: boolean } = { relay: true }): { notInForce: string[]; warnings: string[] } {
  const notInForce: string[] = [];
  const warnings: string[] = [];
  if (policy.bash_sandbox === "on") {
    notInForce.push("bash_sandbox");
    warnings.push("sandbox policy: bash_sandbox is on, but the nested Bash sandbox was not built (RFC 0009), so it has no effect");
  }
  if (!runtime.relay && (policy.guard.trusted !== "off" || policy.guard.untrusted !== "off")) {
    const note = "guard.safeagents: needs the engine relay and the egress proxy; the tool-call guard runs on every engine";
    notInForce.push("guard.safeagents");
    warnings.push(`sandbox policy: ${note}`);
  }
  return { notInForce, warnings };
}
