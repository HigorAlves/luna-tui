// What the generated `delegate` workflow tool (compile.ts) calls. The tool body is a workflow, so
// it only decides and waits; each call out of the eve server is a step the tool file declares
// ("use step" is only found in modules under the app), which calls these over the runner's bridge
// (bridge.ts). `delegate` itself (apps/factory/src/core/run/delegate.ts) runs a helper the stage cannot run natively;
// `helper_start` is the runner's side of a helper that is a native subagent.
import type { AgentRole } from "@hardness/contracts";
import { z } from "zod";

import { DELEGATE_INPUT } from "../../../core/run/delegate.ts";
import { bridge } from "./bridge.ts";

export interface DelegateInput {
  helper: string;
  message: string;
}

/** The tool's input: the helper's role among `roles`, and everything it needs in the message. */
export function delegateInput(roles: [AgentRole, ...AgentRole[]]) {
  return z.object({ helper: z.enum(roles).describe(DELEGATE_INPUT.helper), message: z.string().min(1).describe(DELEGATE_INPUT.message) });
}

/** Asks the runner to start a native subagent's child: its prompt, or why it cannot run. */
export async function startHelper(input: DelegateInput): Promise<{ prompt: string } | { error: string }> {
  return (await bridge("helper_start", input)) as { prompt: string } | { error: string };
}

/** `delegate` over the bridge: the helper's answer, or why it gave none. Not an exception: this runs as a step, and eve runs a step that throws again, which
 *  would start another helper for the same request. The workflow tool fails the call itself. */
export async function delegateOverBridge(input: DelegateInput): Promise<{ answer: unknown } | { error: string }> {
  const value = await bridge("delegate", input);
  return typeof value === "object" && value !== null && "error" in value ? { error: String(value.error) } : { answer: value };
}
