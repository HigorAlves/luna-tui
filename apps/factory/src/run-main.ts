// Runs one pipeline stage inside its container.
//   in:  /in/stage.json, a StageInput from the machine
//   out: /out/result.json (StageOutput), /out/events.jsonl, /out/ledger.json, /out/files/**
//   cwd: /work, the task's worktree
// Stdout is a readable transcript; the board's watch pane follows it with `docker logs -f`. The
// runtime reports the run as events (apps/factory/src/core/events/events.ts): core prints them (apps/factory/src/core/events/transcript.ts) and
// writes them to /out/events.jsonl.
// LUNA_STAGE_DRY_RUN=1 renders the prompt and the SDK options without a model call.
// LUNA_STAGE_DEBUG=1 also writes every SDK message to /out/raw.jsonl.
// A helper on another runtime runs as a child of the stage (apps/factory/src/core/run/delegate.ts), into /out/children/<n>/.
// This file reads the input, renders the prompt and writes the result; the run itself is the
// runtime's (src/runtimes/).
import { PACKS, type RunEvent, type RunInfo, effortProblem, resolveEngine, visionProblem, STAGE_FILE } from "@hardness/contracts";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { makeBundler } from "./core/run/bundles.ts";
import { packForRun } from "./core/run/run-pack.ts";
import { delegationFor, withChildren, withDelegate } from "./core/run/delegate.ts";
import { type Emit, stamped } from "./core/events/events.ts";
import { runInfo } from "./core/run/fingerprint.ts";
import { lunaHandlers } from "./core/tools/luna-tools.ts";
import { EMPTY_RUN, type RunOutcome, finish, settle } from "./core/run/output.ts";
import { cutReason } from "./core/render/data-block.ts";
import { guardJudgeClient } from "./core/guards/judge-client.ts";
import { IMAGE_ROOTS } from "./core/guards/roots.ts";
import { toolCallGuard } from "./core/guards/tool-guard.ts";
import { renderPromptReport } from "./core/render/render.ts";
import { readTemplate } from "./core/render/fragments.ts";
import { factoryTelemetry } from "./core/telemetry/telemetry.ts";
import { readJson, readStageInput } from "./core/run/stage-io.ts";
import { transcript } from "./core/events/transcript.ts";
import { mailboxJudge } from "./core/economy/judge-mailbox.ts";
import { RUNTIMES } from "./runtimes/index.ts";

/** Runs one stage and returns the exit code. `forced` marks the two early ends, which the entry ends with process.exit. `write` takes the transcript; main.ts sends it to stdout. */
export async function runMain(env: NodeJS.ProcessEnv, write: (text: string) => void): Promise<{ code: number; forced: boolean }> {
  const FACTORY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
  const IN = env.LUNA_STAGE_IN ?? "/in/stage.json";
  const OUT = env.LUNA_STAGE_OUT ?? "/out";
  const WORK = env.LUNA_STAGE_WORK ?? "/work";
  const DRY = env.LUNA_STAGE_DRY_RUN === "1";

  const out = (line: string) => write(`${line}\n`);

  mkdirSync(OUT, { recursive: true });
  const input = readStageInput(IN, OUT);
  if (!input) return { code: 1, forced: true };
  // A fix round's verifying run is narrowed here (run-pack.ts): the prompt, the rules and the guard all read the same pack.
  const pack = packForRun(PACKS[input.pack], input);

  // Every event the run emits, in order: printed as it comes, written by finish().
  const events: RunEvent[] = [];
  const print = transcript(out);
  const emit: Emit = (event) => {
    const at = stamped(event);
    events.push(at);
    print(at);
  };

  // The luna tools' state lives here, whatever runtime serves them: the result reads it.
  // The machine answers the build checks through files under /out/checks; a dry run never waits for one.
  const checkWaitMs = DRY ? 0 : Number(env.LUNA_CHECK_WAIT_MS ?? 90_000);
  // The agent commits in its own repository in /work/.git; its commits leave as bundles, at each slice and when the run ends.
  const bundler = makeBundler({ work: WORK, out: OUT });
  const luna = lunaHandlers({ onSliceCommitted: () => void bundler.bundle(), bundleNow: () => void bundler.bundle(), work: WORK, checks: input.context.checks, baseCommit: input.context.baseCommit, commands: [...(pack.kind === "decision" ? [] : pack.access.commands), ...(input.context.grantedCommands ?? [])], ledgerPath: join(OUT, STAGE_FILE.ledger), ledger: input.context.ledger ?? null, decisions: input.decisions, bridge: input.bridge, delegation: input.context.delegation, emit, checksDir: join(OUT, "checks"), checkWaitMs: Number.isFinite(checkWaitMs) ? checkWaitMs : 90_000 });

  // Laminar, when the machine's traces are on: this run's spans nest under the machine's span for it.
  const telemetry = await factoryTelemetry(env);
  if (telemetry.on) out("luna factory · traces on (Laminar)");

  out(`luna factory · pack ${pack.id} as ${pack.kind === "decision" ? "a decision" : (pack.agent ?? "script")} (attempt ${input.attempt})`);

  // Script-only pack (evidence): no model. The outcome comes from the QA manifest e2e left.
  if (pack.kind === "script") {
    const manifest = readJson(join(OUT, "files", "qa", STAGE_FILE.qaManifest)) as { verdict?: string } | null;
    const verdict = manifest?.verdict ?? null;
    const good = verdict === "pass" || verdict === "skipped";
    const note = good ? `qa ${verdict}` : manifest ? `qa verdict: ${verdict ?? "missing"}` : "qa-manifest.json missing or unreadable";
    finish(OUT, pack, { ...EMPTY_RUN, ok: good, text: note, error: good ? null : note }, { ledger: luna.state.ledger, events });
    return { code: 0, forced: true };
  }

  // The model's scratch space: under /tmp, but neither /tmp itself (HOME) nor the Codex home in it.
  const scratch = mkdtempSync(join(tmpdir(), "luna-scratch-"));
  // What the run ran on and its fingerprint, once its runtime is known.
  let info: RunInfo | null = null;
  const startedAt = Date.now();
  let run: RunOutcome;
  try {
    run = await runStage();
  } catch (e) {
    // Whatever failed, the machine still finds a result that says why.
    run = { ...EMPTY_RUN, error: `the stage failed before it finished: ${e instanceof Error ? e.message : String(e)}` };
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
  // What the run committed leaves as a last bundle.
  if (!DRY) bundler.bundle();
  // The spans must leave before the process exits.
  await telemetry.flush();
  // A rate limit, however the runtime learned of it, is one event.
  if (run.rateLimited) emit({ kind: "rate_limit", payload: { resetsAt: run.resetsAt } });
  finish(OUT, pack, run, { ledger: luna.state.ledger, events, run: info });
  return { code: 0, forced: false };

  async function runStage(): Promise<RunOutcome> {
    // A decision pack has no prompt template: its runtime renders the questions and the input itself
    // (apps/factory/src/core/render/decide.ts for Claude and eve, Jev's own wire for Jev).
    let prompt = "";
    let template = JSON.stringify(pack.kind === "decision" ? pack.questions : null);
    if (pack.kind !== "decision") {
      // With its fragments in it: the fingerprint below hashes the text the model gets.
      template = readTemplate(FACTORY_ROOT, pack.template);
      const contextFile = join(WORK, "docs", "agents", "project-context.md");
      const projectContext = existsSync(contextFile) ? readFileSync(contextFile, "utf8") : null;
      const rendered = renderPromptReport({ pack, input: input!, template, projectContext });
      prompt = rendered.prompt;
      writeFileSync(join(OUT, "prompt.md"), prompt);
      // A cut is said where the person looks (the task's events), not only in prompt.md; a cut of the work itself ends the stage.
      if (rendered.cuts.length > 0) {
        out(`luna factory · prompt cut: ${rendered.cuts.map((c) => `${c.name} -${c.chars}`).join(", ")}`);
        emit({ kind: "note", payload: { phase: "prompt_cut", pack: pack.id, cuts: rendered.cuts } });
      }
      const lost = cutReason(rendered.cuts);
      if (lost) return { ...EMPTY_RUN, error: lost };
    }
    // The engine the machine chose, else the pack's default; its runtime runs the stage. An engine
    // on a runtime this factory does not carry yet fails the stage with a reason, not a crash.
    const engine = resolveEngine(input!.engine ?? pack.engines.default);
    const runtime = RUNTIMES[engine.runtime];
    if (!runtime) return { ...EMPTY_RUN, error: `engine ${engine.id} runs on ${engine.runtime}, which is not available in this factory yet` };
    // The run's effort, else the pack's own. Only one the input names is checked here: a pack's own
    // is held to its engines by packages/contracts/src/engines/__tests__/engines.test.ts.
    const effort = input!.effort ?? (pack.kind === "agent" ? pack.effort : "low");
    const problem = input!.effort ? effortProblem(pack.id, engine.id, input!.effort) : null;
    if (problem) return { ...EMPTY_RUN, error: `invalid stage input: ${problem}` };
    // A pack that reads images on a model that cannot: the machine never sends one (engine-choice.ts); refused here too, before any model call.
    const blind = visionProblem(pack, engine.id);
    if (blind) return { ...EMPTY_RUN, error: `invalid stage input: ${blind}` };
    info = runInfo(runtime, engine, pack, template, FACTORY_ROOT, input!.context.economy?.mask, effort);
    const paths = { factoryRoot: FACTORY_ROOT, work: WORK, out: OUT, input: dirname(IN), scratch, images: IMAGE_ROOTS.filter((root) => existsSync(root)) };
    // A helper the runtime does not run itself is a child run through `delegate`; the parent's turns
    // so far are its calls so far, which is never fewer.
    const turnsUsed = () => events.filter((e) => e.kind === "tool_call").length;
    // One tool-call gate for the stage: its helpers and native subagents ask the same one. A dry run has no mailbox, and a decision pack has no tools.
    const policy = input!.context.guard;
    const toolGuard = pack.kind === "agent" && !DRY ? toolCallGuard({ policy, input: input!, paths: { work: WORK, out: OUT }, judge: guardJudgeClient({ checksDir: join(OUT, "checks"), answersDir: policy?.answers }), emit }) : undefined;
    const delegating = delegationFor(runtime.id, { pack, input: input!, paths, runtimes: RUNTIMES, emit, print: out, startedAt, turnsUsed, toolGuard });
    const run = await runtime.run({ pack, engine, input: input!, effort, prompt, paths, luna: withDelegate(luna, delegating), dry: DRY, emit, delegate: delegating?.tool ?? null, telemetry, ...(toolGuard && { toolGuard }), judge: pack.kind === "agent" ? mailboxJudge(join(OUT, "checks")) : null });
    // A dry run answers nothing unless the test seam gave it an answer; that one is settled.
    return withChildren(DRY && run.structured === null ? run : settle(run, pack), delegating);
  }
}
