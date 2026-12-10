// What main.ts hands a runtime and what it gets back. A runtime runs one prepared stage on its
// vendor's SDK; reading the input, rendering the prompt and writing the result stay in main.ts.
import type { Effort, Pack, ResolvedEngine, RuntimeId, StageInput } from "@hardness/contracts";

import type { ToolCallGuard } from "../guards/tool-guard.ts";
import type { DelegateTool } from "./delegate.ts";
import type { JudgePort } from "../economy/session.ts";
import type { Emit } from "../events/events.ts";
import type { RunOutcome } from "./output.ts";
import type { FactoryTelemetry } from "../telemetry/telemetry.ts";

export interface RunContext {
  pack: Pack;
  /** The engine the stage runs on, resolved to its pinned model ID; its runtime is this one. */
  engine: ResolvedEngine;
  input: StageInput;
  /** How hard the model thinks: the input's effort, else the pack's own (main.ts settles it); absent means the pack's own. */
  effort?: Effort;
  prompt: string;
  paths: {
    /** The factory package: roles/, prompts/ and plugin/ are read from here. */
    factoryRoot: string;
    /** The task's worktree, the run's cwd. */
    work: string;
    /** Where the run's files go (/out). */
    out: string;
    /** The image mounts present in this container (apps/factory/src/core/guards/roots.ts IMAGE_ROOTS): read roots, never written. Absent means none. */
    images?: string[];
    /** The folder the stage input was read from (/in): the model may read it. */
    input: string;
    /** The run's scratch folder under /tmp, made fresh per run: the model's HOME and TMPDIR, the
     *  one place outside the worktree and the output its tools may write. */
    scratch: string;
  };
  /** The luna tools (apps/factory/src/core/tools/luna-tools.ts): `call`, which each runtime serves its own way (Claude as
   *  an in-process MCP server, eve over a loopback bridge); their state stays in core. */
  luna: { call: (tool: string, args: unknown) => Promise<unknown> };
  /** LUNA_STAGE_DRY_RUN=1: build and print the run's options without a model call. */
  dry: boolean;
  /** Reports the run: core prints the transcript from these events and writes them to
   *  /out/events.jsonl. A runtime writes no transcript line of its own. */
  emit: Emit;
  /** The `delegate` tool, when the pack hands work to a helper this runtime does not run itself
   *  (apps/factory/src/core/run/delegate.ts): a runtime serves it beside the luna tools, its calls go to `luna.call`.
   *  Null in a child: delegation has depth 1. */
  delegate?: DelegateTool | null;
  /** Laminar inside the container (apps/factory/src/core/telemetry/telemetry.ts): wraps query(), registers the AI SDK; off
   *  (NO_TELEMETRY) when the machine passed no key, and when a test builds the context without it. */
  telemetry?: FactoryTelemetry;
  /** What to ask when the run reaches its turn cap with no answer: the runtime resumes it once, for a few turns and no tools, so what it read is not lost.
   *  Only a helper has it, and only the Claude runtime can do it. */
  closing?: string;
  /** Where the loop guard's question goes and its answer comes from (core/economy/session.ts). Without
   *  one the guard asks nothing and keeps its backstop. */
  judge?: JudgePort | null;
  /** The tool-call gate every runtime asks after the hard policy (apps/factory/src/core/guards/tool-guard.ts, RFC 0012). One object per stage: a helper's run gets the same one, so a block in a helper ends the parent. Absent in a test that builds the context by hand: no scan runs then. */
  toolGuard?: ToolCallGuard;
}

/** What a runtime gives the model besides the prompt, as its fingerprint reads it (apps/factory/src/core/run/fingerprint.ts). */
export interface Instructions {
  /** The role as this runtime sends it: the body, its helpers' bodies, the runtime's addendum. */
  role: string;
  /** The factory rules, in this runtime's tool names. */
  rules: string;
  /** The skills it loads, by name. */
  skills: string[];
}

export const NO_INSTRUCTIONS: Instructions = { role: "", rules: "", skills: [] };

export interface Runtime {
  id: RuntimeId;
  /** The SDK it runs on, by package name: the run record reads its installed version. */
  sdk: string;
  instructions(pack: Pack, factoryRoot: string): Instructions;
  run(ctx: RunContext): Promise<RunOutcome>;
}

/** When a runtime ends the stage itself: a little before the machine kills the container at the
 *  stage's time limit, so the run still writes a result that says why. */
export const deadlineMs = (timeoutMs: number): number => timeoutMs - Math.min(10_000, Math.round(timeoutMs / 10));
