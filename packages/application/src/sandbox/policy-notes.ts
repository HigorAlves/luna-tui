import type { MachinePolicy } from "@hardness/contracts";

/** The policy keys that are set but do nothing, and a startup warning for each. Today only `bash_sandbox: on`: the nested Bash sandbox was not built (RFC 0009). */
export function sandboxPolicyNotes(policy: MachinePolicy): { notInForce: string[]; warnings: string[] } {
  if (policy.bash_sandbox !== "on") return { notInForce: [], warnings: [] };
  return { notInForce: ["bash_sandbox"], warnings: ["sandbox policy: bash_sandbox is on, but the nested Bash sandbox was not built (RFC 0009), so it has no effect"] };
}
