// The core guards (apps/factory/src/core/guards/guards.ts) as the Agent SDK's PreToolUse hooks: one matcher for Bash, one
// for the write tools, one for the read tools, one for WebFetch. A refused call gets the SDK's deny shape with the
// reason for the model. Every decision, allowed or refused, is also handed to `onDecision`, which
// the runtime turns into the call's event.
import type { HookCallbackMatcher, HookInput, HookJSONOutput } from "@anthropic-ai/claude-agent-sdk";
import type { Observation } from "@hardness/contracts";

import type { GuardStep } from "../../core/economy/guard.ts";
import type { EconomySession } from "../../core/economy/session.ts";
import { SLOT_WAIT_MS, type SlotClient } from "../../core/economy/slot-mailbox.ts";
import { type GuardContext, type GuardDecision, type GuardedCall, checkCall } from "../../core/guards/guards.ts";
import { GUARD_JUDGE_WAIT_MS } from "../../core/guards/judge-client.ts";
import type { ScanCall } from "@hardness/contracts";
import type { ToolCallGuard } from "../../core/guards/tool-guard.ts";

export { branchPrefixFor, guardBash, guardWrite, type GuardContext } from "../../core/guards/guards.ts";

const WRITE_TOOLS = ["Write", "Edit", "MultiEdit", "NotebookEdit"];
const READ_TOOLS = ["Read", "Glob", "Grep"];
const GUARDED = new Set(["Bash", ...WRITE_TOOLS, ...READ_TOOLS, "WebFetch"]);

/** Whether a tool's calls pass a guard here. With the tool-call gate on, a luna or bridged MCP tool does too: its arguments are scanned. */
export const isGuarded = (tool: string, gated = false): boolean => GUARDED.has(tool) || (gated && tool.startsWith("mcp__"));

/** Hears every guard decision: the SDK's call id, the tool, its input and what the guard said. */
export type OnDecision = (id: string, tool: string, input: unknown, decision: GuardDecision) => void;

function deny(reason: string): HookJSONOutput {
  return {
    hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason },
  };
}

const toolInput = (input: HookInput): unknown => ("tool_input" in input ? input.tool_input : undefined);

/** The tool-call gate (RFC 0012) as the hooks ask it: the gate, and whether the machine's judge answers. That decides how long a hook may wait. */
export interface Gate {
  guard: ToolCallGuard;
  judge: boolean;
}

/** What a write adds to a file: a Write's content, an Edit's new text, a MultiEdit's edits, a notebook edit's source. */
function contentOf(input: HookInput): string | undefined {
  const target = toolInput(input);
  if (typeof target !== "object" || target === null) return undefined;
  const fields = target as Record<string, unknown>;
  const parts: unknown[] = [fields.content, fields.new_string, fields.new_source];
  if (Array.isArray(fields.edits)) for (const edit of fields.edits) parts.push((edit as { new_string?: unknown } | null)?.new_string);
  const text = parts.filter((p): p is string => typeof p === "string").join("\n");
  return text === "" ? undefined : text;
}

/** Wraps a call as a hook callback. Fails closed: an exception while reading the input is a deny. With a gate, the hard policy's decision goes to it, and its answer is final. */
function asHook(callOf: (input: HookInput) => GuardedCall, ctx: GuardContext, onDecision?: OnDecision, afterAllowed?: (input: HookInput, id: string) => Promise<void>, gate?: Gate): (input: HookInput, id: string | undefined) => Promise<HookJSONOutput> {
  return async (input, id) => {
    let decision: GuardDecision;
    let call: GuardedCall | null = null;
    try {
      call = callOf(input);
      decision = checkCall(call, ctx);
    } catch (error) {
      decision = { allow: false, reason: `guard failed closed: ${error instanceof Error ? error.message : String(error)}` };
    }
    if (gate && call !== null) {
      const content = contentOf(input);
      const scan: ScanCall = { tool: call.tool as ScanCall["tool"], input: call.input, ...(content !== undefined && { content }) };
      decision = await gate.guard.review({ id: id ?? ("tool_use_id" in input ? String(input.tool_use_id) : ""), rawTool: "tool_name" in input ? input.tool_name : "tool", scan, hard: decision });
    }
    // Hearing the decision never changes it.
    try {
      onDecision?.(id ?? "", "tool_name" in input ? input.tool_name : "tool", toolInput(input), decision);
    } catch {}
    // A call the guard allowed may wait for a run slot; one it refused never asks for one.
    if (decision.allow && afterAllowed) await afterAllowed(input, id ?? ("tool_use_id" in input ? String(input.tool_use_id) : "")).catch(() => {});
    return decision.allow ? {} : deny(decision.reason);
  };
}

/** The SDK's own tool that carries a structured answer. */
const ANSWER_TOOL = "StructuredOutput";

/** The hooks of a run that may only answer now: every call but the answer itself is refused. The tool list stays as it was, so the session's cached prompt
 *  still holds. */
export function answerOnly(reason: string): HookCallbackMatcher[] {
  return [{ hooks: [async (input) => ("tool_name" in input && input.tool_name === ANSWER_TOOL ? {} : deny(reason))] }];
}

/** The shell command of a Bash call, or "". */
function commandOf(input: HookInput): string {
  const target = toolInput(input);
  return typeof target === "object" && target !== null && typeof (target as { command?: unknown }).command === "string" ? (target as { command: string }).command : "";
}

/** The hook time of a Bash call that may wait for a slot: the client's longest wait and a minute. */
const SLOT_HOOK_TIMEOUT_S = Math.ceil(SLOT_WAIT_MS / 1000) + 60;

/** The write tools name their target `file_path`, a notebook edit `notebook_path`. */
function writePath(input: HookInput): { path: unknown } {
  const target = toolInput(input);
  if (typeof target !== "object" || target === null) return { path: undefined };
  const fields = target as Record<string, unknown>;
  return { path: typeof fields.file_path === "string" ? fields.file_path : fields.notebook_path };
}

/** Read names its target `file_path`; Glob and Grep a folder `path` (the worktree when absent). Glob's `pattern` may name a folder of its own.
 *  Grep's `pattern` is the text it looks for (`search`). Its `glob` names the files it looks in. */
function readPath(input: HookInput): { path: unknown; pattern?: unknown; search?: unknown } {
  const target = toolInput(input);
  if (typeof target !== "object" || target === null) return { path: undefined };
  const fields = target as Record<string, unknown>;
  if ("tool_name" in input && input.tool_name === "Read") return { path: fields.file_path };
  if ("tool_name" in input && input.tool_name === "Grep") return { path: fields.path ?? ".", pattern: fields.glob, search: fields.pattern };
  return { path: fields.path ?? ".", pattern: "tool_name" in input && input.tool_name === "Glob" ? fields.pattern : undefined };
}

/** The SDK hook matchers for PreToolUse: one for Bash, one for the write tools, one for the read
 *  tools, one for WebFetch. Fails closed: any exception inside a guard denies. */
export function preToolUseGuards(ctx: GuardContext, onDecision?: OnDecision, slots?: SlotClient | null, gate?: Gate): HookCallbackMatcher[] {
  // A call may wait for the machine's judge: the SDK's default hook time (a minute) is shorter than the longest wait.
  const judgeS = gate?.judge ? Math.ceil(GUARD_JUDGE_WAIT_MS / 1000) + 30 : 0;
  const within = (seconds: number): { timeout?: number } => (seconds > 0 ? { timeout: seconds } : {});
  return [
    {
      matcher: "^Bash$",
      hooks: [asHook((input) => ({ tool: "bash", input: toolInput(input) }), ctx, onDecision, slots ? (input, id) => slots.before(id, commandOf(input)) : undefined, gate)],
      // A command may also wait for a run slot, which takes longer still.
      ...within(Math.max(slots ? SLOT_HOOK_TIMEOUT_S : 0, judgeS)),
    },
    { matcher: `^(${WRITE_TOOLS.join("|")})$`, hooks: [asHook((input) => ({ tool: "write", input: writePath(input) }), ctx, onDecision, undefined, gate)], ...within(judgeS) },
    { matcher: `^(${READ_TOOLS.join("|")})$`, hooks: [asHook((input) => ({ tool: "read", input: readPath(input) }), ctx, onDecision, undefined, gate)], ...within(judgeS) },
    { matcher: "^WebFetch$", hooks: [asHook((input) => ({ tool: "fetch", input: toolInput(input) }), ctx, onDecision, undefined, gate)], ...within(judgeS) },
    // The luna tools and the machine's bridged tools (RFC 0013). The hard policy has no rule for them. The gate scans their arguments for data posted out.
    ...(gate ? [{ matcher: "^mcp__", hooks: [asHook((input) => ({ tool: "tool", input: toolInput(input) }), ctx, onDecision, undefined, gate)], ...within(judgeS) }] : []),
  ];
}

/** Hears what the economy session made of a finished call: the SDK's call id, its observation, the step. */
export type OnSettled = (id: string, observation: Observation | undefined, step: GuardStep) => void;

const RESULT_CAP = 20000;
/** The keys of a response object that hold its text, in the order upstream reads them. */
const TEXT_KEYS = ["stdout", "stderr", "output", "aggregated_output", "formatted_output", "content", "result", "error", "message", "text_result_for_llm"];

/** A tool's response as text for the observer, as upstream's host reads it: a string as is; a list by its items' `text`; an Edit or
 *  Write response (a `structuredPatch`, or the file tools' `create`/`update` shape) as nothing, since its fields echo what was written;
 *  any other object by its string values under the text keys. The text is read and dropped, never emitted. */
function outputText(response: unknown): string {
  return responseText(response).slice(0, RESULT_CAP);
}

function responseText(response: unknown): string {
  if (typeof response === "string") return response;
  if (Array.isArray(response)) return response.flatMap((item) => (typeof item === "object" && item !== null && typeof (item as { text?: unknown }).text === "string" ? [(item as { text: string }).text] : [])).join("\n");
  if (typeof response !== "object" || response === null) return "";
  const fields = response as Record<string, unknown>;
  if ("structuredPatch" in fields) return "";
  if ((fields.type === "create" || fields.type === "update") && (typeof fields.filePath === "string" || typeof fields.file_path === "string")) return "";
  return TEXT_KEYS.flatMap((key) => (typeof fields[key] === "string" ? [fields[key] as string] : [])).join("\n");
}

/** The PostToolUse and PostToolUseFailure matchers of the token economy, for every tool: each
 *  finished call goes to the session, and a redirect goes back to the model as the hook's additional
 *  context. Fails open, unlike the guards: a fault here costs the economy, never the run. */
export function postToolUseEconomy(session: EconomySession, onSettled: OnSettled): { PostToolUse: HookCallbackMatcher[]; PostToolUseFailure: HookCallbackMatcher[] } {
  const hook = (event: "PostToolUse" | "PostToolUseFailure") => async (input: HookInput, id: string | undefined): Promise<HookJSONOutput> => {
    try {
      if (!("tool_name" in input) || input.hook_event_name !== event) return {};
      const failed = input.hook_event_name === "PostToolUseFailure";
      const output = failed ? String(input.error ?? "") : outputText(input.tool_response);
      const callId = id ?? input.tool_use_id;
      // A subagent's call is observed for its event; the guard counts the main thread's calls only, and a redirect would land in the wrong context.
      const subagent = typeof input.agent_id === "string" && input.agent_id !== "";
      const { observation, step } = session.settled({ id: callId, tool: input.tool_name, input: input.tool_input, output, ok: !failed, subagent });
      onSettled(callId, observation, step);
      return !subagent && step.kind === "redirect" ? { hookSpecificOutput: { hookEventName: event, additionalContext: step.text } } : {};
    } catch {
      return {};
    }
  };
  return { PostToolUse: [{ hooks: [hook("PostToolUse")] }], PostToolUseFailure: [{ hooks: [hook("PostToolUseFailure")] }] };
}

/** The PostToolUse and PostToolUseFailure matchers of the run slots: a Bash call that ends, in either way, gives its slot back, and a memory death without one is told to the agent. Fails open. */
export function postToolUseSlots(slots: SlotClient): { PostToolUse: HookCallbackMatcher[]; PostToolUseFailure: HookCallbackMatcher[] } {
  const hook = (event: "PostToolUse" | "PostToolUseFailure") => async (input: HookInput, id: string | undefined): Promise<HookJSONOutput> => {
    try {
      if (!("tool_name" in input) || input.tool_name !== "Bash") return {};
      const failed = event === "PostToolUseFailure";
      const output = failed ? String((input as { error?: unknown }).error ?? "") : outputText((input as { tool_response?: unknown }).tool_response);
      const subagent = typeof (input as { agent_id?: unknown }).agent_id === "string" && (input as { agent_id: string }).agent_id !== "";
      const note = slots.after(id ?? String((input as { tool_use_id?: unknown }).tool_use_id ?? ""), { command: commandOf(input), ok: !failed, output });
      return note && !subagent ? { hookSpecificOutput: { hookEventName: event, additionalContext: note } } : {};
    } catch {
      return {};
    }
  };
  return { PostToolUse: [{ matcher: "^Bash$", hooks: [hook("PostToolUse")] }], PostToolUseFailure: [{ matcher: "^Bash$", hooks: [hook("PostToolUseFailure")] }] };
}
