// Replay evals (RFC 0003 §3): runs a pack's cases on an engine in the stage image, exactly like
// the machine runs a pack (runPackOnce: the docker sandbox and only that engine's credential),
// then grades each answer: the pack's schema, the case's checks, then the eval_judge pack.
//
//   pnpm eval --pack slack_triage --engine codex:luna [--against claude:haiku] [--case <id>]...
//             [--effort low|medium|high] [--guard off|log|block] [--no-judge | --judge] [--trials N] [--dataset <name>] [--save-baseline] [--image hardness-runner:dev]
//   (RUNNER_QA_IMAGE names the QA image a browser pack runs in; a case with an mcp/ folder replays it)
//
// A decision pack runs without the judge (its grade is the label and the confidence); --judge adds it.
// --trials N runs each case N times, each in its own container; --dataset <name> takes the cases from
// that Laminar dataset (its labelled datapoints) instead of the folder. --effort sets the run's effort
// (the pack's own without it); its baselines and run folders carry @<effort>.
// --guard sets the tool-call guard's mode (off, log or block; log by default). An eval has no judge. Each guard call is a line in the output.
//
// Set LMNR_PROJECT_API_KEY (or ~/.config/hardness/lmnr-project-api-key) and each case is a trace and each
// engine's run an evaluation in your local Laminar (compose profile observe); MACHINE_TRACES=full attaches transcripts.
//
// Needs a model credential, so it runs locally, never in CI. Run folders (input, output,
// transcript) stay under evals/.runs/ for reading; delete them whenever.
import { EngineId, PACKS, PackId } from "@hardness/contracts";
import { machineCredentials } from "@hardness/adapters/credentials";
import { bridgeFor } from "@hardness/application/e2e";
import { execInSandbox, imageExists, readFactoryGuard, runSandbox } from "@hardness/adapters/docker";
import { exec } from "@hardness/adapters/process";
import { loadConfig } from "@hardness/machine/config";
import { buildEgress } from "@hardness/machine/egress";
import { replayMcp } from "@hardness/adapters/mcp";
import { PolicyStore } from "@hardness/application/projects";
import { outputError, runPackOnce } from "@hardness/application/agents";
import { type Evaluation, buildTelemetry, noTelemetry, tracesFromEnv } from "@hardness/machine/telemetry";
import { collectorGate } from "./src/collector.ts";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";

import { type EvalCase, FIXTURE_PREFIX, baselinePath, bridgeGrantsOf, caseInput, datasetCases, diffsAsked, engineSlug, judgeInput, loadCases, mcpServersOf, mountsOf, parseEffort, parseGuard, parseTrials, prepareWorktree, resolveCase, verdictOf } from "./src/cases.ts";
import { IGNORED_EFFORT, effortProblems, honourEffort, visionProblems } from "./src/effort-check.ts";
import type { CheckResult } from "./src/expect.ts";
import { formatDiff, formatScorecard } from "./src/format.ts";
import { type CaseResult, type JudgeVerdict, type Scorecard, caseResult, diffScorecards, gradeAnswer, scorecard } from "./src/grade.ts";
import { evalDatapoint } from "./src/report.ts";
import { evalSandbox } from "./src/sandbox.ts";
import { isRepoCheck } from "./src/expect.ts";
import { collectFacts, readDiff, repoSummary } from "./src/repo-facts.ts";
import { gradeRepo } from "./src/repo-grade.ts";
import { type RunCheckDeps } from "./src/run-check.ts";
import { CHECKOUT_PACKS, type CaseWorkspace, EVAL_IDENTITY, prepareWorkspace, useMachineRepos } from "./src/workspace.ts";

const EVALS = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(EVALS, "..");

const { values } = parseArgs({
  options: {
    pack: { type: "string" },
    engine: { type: "string" },
    against: { type: "string" },
    case: { type: "string", multiple: true },
    "no-judge": { type: "boolean", default: false },
    judge: { type: "boolean", default: false },
    trials: { type: "string" },
    effort: { type: "string" },
    guard: { type: "string" },
    dataset: { type: "string" },
    "save-baseline": { type: "boolean", default: false },
    image: { type: "string", default: process.env.RUNNER_IMAGE ?? "hardness-runner:dev" },
  },
});

function fail(message: string): never {
  process.stderr.write(`eval: ${message}\n`);
  process.exit(2);
}

const pack = PackId.safeParse(values.pack).data ?? fail(`--pack must be one of ${PackId.options.join(", ")}`);
const engineOf = (raw: string | undefined, flag: string) => EngineId.safeParse(raw).data ?? fail(`${flag} must be one of ${EngineId.options.join(", ")}`);
const engines = [engineOf(values.engine, "--engine"), ...(values.against ? [engineOf(values.against, "--against")] : [])];
// A decision's grade is its label and its confidence: no judge unless asked for.
const judge = values["no-judge"] || (PACKS[pack].kind === "decision" && !values.judge) ? null : PACKS.eval_judge.engines.default;
const trials = (() => {
  try {
    return parseTrials(values.trials);
  } catch (error) {
    return fail((error as Error).message);
  }
})();
const effort = (() => {
  try {
    return parseEffort(values.effort);
  } catch (error) {
    return fail((error as Error).message);
  }
})();
// The tool-call guard's mode for each run (RFC 0012): log by default, so a case is never held and the entries are printed.
const guardMode = (() => {
  try {
    return parseGuard(values.guard);
  } catch (error) {
    return fail((error as Error).message);
  }
})();
// An effort a pack or an engine cannot run is refused here, before any case runs or any baseline is written.
const unrunnable = effortProblems(pack, engines, effort);
if (unrunnable) fail(unrunnable);
// A pack that reads images on a model that cannot is refused here too, before any case runs or any baseline is written.
const blind = visionProblems(pack, engines);
if (blind) fail(blind);
const image = values.image!;
// A browser pack runs in the QA image (as the machine runs it); every other pack, and the judge, in the stage image.
const qaImage = process.env.RUNNER_QA_IMAGE ?? "hardness-runner-qa:dev";
const imageOf = (of: PackId) => (evalSandbox(of, false).image === "qa" ? qaImage : image);
// The sandbox a real run of the pack gets: the engine relay as the machine sets it (no real token in the stage), the pack's own egress list, a trusted card.
// MACHINE_EGRESS=off and MACHINE_ENGINE_RELAY apply here too.
const machineConfig = loadConfig(process.env);
const sandboxOf = (of: PackId) => evalSandbox(of, machineConfig.egress.relay);
const credentials = machineCredentials(sandboxOf(pack).credentials);
const policies = new PolicyStore({ machinePolicy: machineConfig.sandboxPolicy });
const egress = buildEgress({ egress: machineConfig.egress, runnerImage: image, traces: tracesFromEnv(), sandboxPolicy: machineConfig.sandboxPolicy }, policies);

// Traces and evaluations go to the same local Laminar the machine reports to, when a key is set.
// A collector that is down is one line and a run with no traces; the SDK is not even loaded.
const gate = await collectorGate(tracesFromEnv());
if (!gate.ok && values.dataset) fail(gate.line);
if (!gate.ok) console.log(gate.line);
const telemetry = gate.ok ? await buildTelemetry(tracesFromEnv()) : noTelemetry();
if (telemetry.mode !== "off") console.log(`laminar: each case is a trace (${telemetry.mode}); each engine's run an evaluation in group ${pack}`);

let cases: EvalCase[];
try {
  if (values.dataset) {
    if (telemetry.mode === "off") fail("--dataset needs Laminar: set LMNR_PROJECT_API_KEY");
    const pulled = datasetCases(pack, await telemetry.datasets.pull(values.dataset));
    for (const s of pulled.skipped) console.log(`skipped ${s.taskId}: ${s.reason}`);
    cases = values.case?.length ? pulled.cases.filter((c) => values.case!.includes(c.id)) : pulled.cases;
  } else cases = loadCases(EVALS, pack, values.case ?? []);
} catch (error) {
  fail((error as Error).message);
}
if (cases.length === 0) fail(values.dataset ? `no labelled datapoints in the dataset ${values.dataset}` : `no cases under evals/${pack}/cases`);
if (!(await imageExists(image))) fail(`no image ${image}: build it with \`pnpm --filter @hardness/machine runner:build\``);
if (imageOf(pack) !== image && !(await imageExists(imageOf(pack)))) fail(`no image ${imageOf(pack)}: ${pack} drives a browser; build it with \`pnpm --filter @hardness/machine runner-qa:build\``);
for (const engine of new Set([...engines, ...(judge ? [judge] : [])])) {
  const found = await credentials.check(engine);
  if (!found.available) fail(`${engine}: ${found.reason}`);
}
for (const engine of engines) {
  if (!PACKS[pack].engines.allowed.includes(engine)) console.log(`note: ${engine} is not in ${pack}'s allowed engines; running it as a candidate`);
}

/** No machine answers the checks mailbox in an eval: a scope_check or a red check reads `skipped` after this wait instead of the machine's 90 s.
 *  The request files stay in out/checks for a check to read. */
const CHECK_WAIT_ENV = { LUNA_CHECK_WAIT_MS: "1500" };

let effortIgnored = false;
const stamp = new Date().toISOString().replace(/[:.]/g, "-");
// Each work folder's machine repository (M) lives under the run's own folder; set once, for this process (cases run one at a time).
useMachineRepos(join(EVALS, ".runs", stamp, "repos"));
/** A run check's command runs in the stage image, over a copy of the run's tree, with no network. */
const runChecks: RunCheckDeps = { image, git: (args, options) => exec("git", args, options), sandbox: (r, options) => execInSandbox(r, options) };
const slug = (text: string) => text.toLowerCase().replace(/[^a-z0-9]+/g, "-");

/** One case on one engine: run it, grade it, and (when the answer is on the schema) judge it. */
async function runCase(evalCase: EvalCase, engine: EngineId, index: number, trial: number, evaluation: Evaluation): Promise<CaseResult> {
  const runDir = join(EVALS, ".runs", stamp, engineSlug(engine, effort).toLowerCase(), trial > 1 ? `${evalCase.id}-trial-${trial}` : evalCase.id);
  mkdirSync(runDir, { recursive: true });
  // A fixture case runs on the machine's kind of workspace: the fixture repo, M and the agent's scratch repository (a checkout run for setup).
  // Its placeholders are filled from the built repository. Any other case gets an empty /work, as before.
  let ws: CaseWorkspace | null = null;
  if (evalCase.input.task.repoPath.startsWith(FIXTURE_PREFIX)) {
    ws = await prepareWorkspace({ root: ROOT, repoPath: evalCase.input.task.repoPath, branch: evalCase.input.task.branch, spec: evalCase.repo, caseDir: evalCase.caseDir ?? runDir, runDir, mode: CHECKOUT_PACKS.has(pack) ? "checkout" : "workspace" });
    const diffs: Record<string, string> = {};
    for (const d of diffsAsked(evalCase)) diffs[`${d.from}..${d.to}`] = await readDiff(ws, ws.commits[d.from]!, ws.commits[d.to]!);
    evalCase = resolveCase(evalCase, { commits: ws.commits, diffs });
  }
  const worktree = ws ? ws.work : prepareWorktree(evalCase.input, ROOT, runDir);
  // Writable as the machine runs the pack, on a workspace only (never a checkout); the agent commits as the evals identity, and with the pack's helpers' credentials too.
  const writable = ws?.mode === "workspace" && sandboxOf(pack).writable;
  const span = telemetry.run({ kind: "eval", pack, engine, client: "eval", sessionId: `eval-${pack}-${stamp}` });
  const started = Date.now();
  // An eval is always replay: the case's recorded design servers answer the bridge; nothing connects (MCP_BRIDGE_MODE is not read).
  let bridge: NonNullable<Parameters<typeof runPackOnce>[0]["bridge"]> | undefined;
  if (evalCase.mcpDir) {
    const mcp = replayMcp(mcpServersOf(evalCase.mcpDir), evalCase.mcpDir);
    const { tools } = await bridgeFor({ mcp, pack: bridgeGrantsOf(pack), repo: {}, trust: "trusted", untrusted: "deny" });
    bridge = { tools, mcp, designDir: join(runDir, "design"), log: () => {} };
  }
  const run = await runPackOnce(
    { name: `hardness-eval-${slug(pack)}-${slug(evalCase.id)}-${slug(engine)}-${stamp.slice(11, 19)}${trial > 1 ? `-t${trial}` : ""}`, image: imageOf(pack), runDir, worktree, ...(writable ? { writable: true, gitIdentity: EVAL_IDENTITY } : {}), helperCredentials: PACKS[pack].kind === "agent", input: caseInput(evalCase.input, engine, effort), engine, labels: { luna: "eval" }, extraEnv: { ...span.childEnv(), ...CHECK_WAIT_ENV }, egressKind: sandboxOf(pack).egressKind, trust: sandboxOf(pack).trust, guard: guardMode, ...(bridge ? { bridge } : {}), ...(evalCase.mountsDir ? { mounts: mountsOf(evalCase.mountsDir) } : {}) },
    { credentials, sandbox: runSandbox, policies, readGuardCalls: readFactoryGuard, ...(egress ? { egress } : {}) },
  ).catch((error: Error) => ({ output: null, error: error.message }) as const);
  // What the guard saw in the case: one line per call, in fixed words. The default mode only records.
  for (const call of "guard" in run ? (run.guard ?? []) : []) console.log(`  ${evalCase.id}: guard ${call.verdict} ${call.tool}${call.signals.length ? ` (${call.signals.map((signal) => signal.id).join(", ")})` : ""}`);
  const caseRun = { id: evalCase.id, output: run.output, error: run.error, wallMs: Date.now() - started };
  const { answer, schema, checks } = gradeAnswer(pack, evalCase.expect, caseRun);
  // The repository's facts, read only through M after the bundle import (never the work folder's .git), then its checks; the run checks in the stage image with no network.
  let repoChecks: CheckResult[] = [];
  let repoText: string | undefined;
  if (ws) {
    try {
      const facts = await collectFacts(ws, { runDir, checks: evalCase.expect.checks.filter(isRepoCheck) });
      for (const note of facts.notes) console.log(`  ${evalCase.id}: ${note}`);
      repoChecks = await gradeRepo(evalCase, ws, facts, answer ?? {}, { fixtureDir: join(ROOT, evalCase.input.task.repoPath), run: runChecks });
      repoText = repoSummary(facts);
      writeFileSync(join(runDir, "repo.txt"), `${repoText}\n`);
    } catch (error) {
      repoChecks = evalCase.expect.checks.filter(isRepoCheck).map(() => ({ check: "the repository could not be read", pass: false, detail: (error as Error).message }));
    }
  }
  let verdict: JudgeVerdict | null = null;
  if (judge && schema.pass) verdict = await judgeAnswer(evalCase, answer, [...checks, ...repoChecks], judge, join(runDir, "judge"), repoText);
  else if (judge) verdict = { error: "not judged: no answer on the schema" };
  const honoured = honourEffort(effort, run.output, caseResult(pack, evalCase.expect, caseRun, verdict, repoChecks));
  if (honoured.ignored) effortIgnored = true;
  const result = { ...honoured.result, ...(trials > 1 ? { trial } : {}) };
  await span.end({
    outcome: result.pass ? "pass" : "fail",
    engine,
    error: run.error ?? (run.output && !run.output.ok ? outputError(run.output) : null),
    summary: run.output?.summary ?? null,
    model: result.model,
    turns: result.turns,
    costUsd: result.costUsd,
    durationMs: result.durationMs,
    info: run.output?.run ?? null,
    transcriptPath: join(runDir, "transcript.log"),
  });
  await evaluation.record(evalDatapoint(evalCase, result, answer, index, span.traceId()));
  console.log(`${result.pass ? "PASS" : "FAIL"} ${pack}/${evalCase.id}${trial > 1 ? ` (trial ${trial})` : ""} on ${engine}${verdict && "score" in verdict ? ` · judge ${verdict.score.toFixed(2)}` : ""}`);
  return result;
}

async function judgeAnswer(evalCase: EvalCase, answer: unknown, checks: CheckResult[], engine: EngineId, runDir: string, repo?: string): Promise<JudgeVerdict> {
  mkdirSync(join(runDir, "work"), { recursive: true });
  const run = await runPackOnce(
    { name: `hardness-eval-judge-${slug(evalCase.id)}-${stamp.slice(11, 19)}-${Math.random().toString(36).slice(2, 6)}`, image, runDir, worktree: join(runDir, "work"), input: judgeInput(evalCase, answer, engine, checks, repo), engine, labels: { luna: "eval" }, egressKind: sandboxOf("eval_judge").egressKind, trust: sandboxOf("eval_judge").trust },
    { credentials, sandbox: runSandbox, policies, ...(egress ? { egress } : {}) },
  ).catch((error: Error) => ({ output: null, error: error.message }) as const);
  if (run.error !== null) return { error: `judge: ${run.error}` };
  if (!run.output.ok) return { error: `judge: ${outputError(run.output)}` };
  return verdictOf(run.output.answer, run.output.usage.costUsd);
}

const cards: Scorecard[] = [];
for (const engine of engines) {
  const evaluation = await telemetry.evaluation({ name: `${engine} ${stamp.slice(0, 10)}`, groupName: pack, metadata: { pack, engine, ...(effort ? { effort } : {}), judge, trials, cases: cases.map((c) => c.id) } });
  const results: CaseResult[] = [];
  for (const [index, evalCase] of cases.entries()) for (let trial = 1; trial <= trials; trial++) results.push(await runCase(evalCase, engine, index * trials + trial - 1, trial, evaluation));
  await evaluation.finish();
  if (evaluation.id) console.log(`laminar: evaluation ${evaluation.id} (${engine} on ${pack})`);
  const card = scorecard({ pack, engine, judge, at: new Date().toISOString(), ...(effort ? { effort } : {}), ...(trials > 1 ? { trials } : {}) }, results);
  cards.push(card);
  writeFileSync(join(EVALS, ".runs", stamp, `${engineSlug(engine, effort).toLowerCase()}-${pack}.json`), `${JSON.stringify(card, null, 2)}\n`);
}

for (const card of cards) {
  console.log(`\n${formatScorecard(card)}`);
  const path = baselinePath(EVALS, card.engine, pack, card.effort);
  if (values["save-baseline"] && effortIgnored) {
    console.log(`  baseline NOT saved: ${IGNORED_EFFORT}`);
  } else if (values["save-baseline"]) {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, `${JSON.stringify(card, null, 2)}\n`);
    console.log(`  baseline saved: ${path.slice(ROOT.length + 1)}`);
  } else if (existsSync(path)) {
    const base = JSON.parse(readFileSync(path, "utf8")) as Scorecard;
    console.log(formatDiff(diffScorecards(base, card), `  against its baseline (${base.at.slice(0, 10)})`));
  } else {
    console.log("  no baseline yet: --save-baseline writes one");
  }
}
if (effortIgnored) {
  console.log(`\n${IGNORED_EFFORT}`);
  process.exitCode = 1;
}
if (cards.length === 2) console.log(`\n${formatDiff(diffScorecards(cards[1]!, cards[0]!))}`);
await telemetry.flush();
console.log(`\nrun folders: ${join(EVALS, ".runs", stamp).slice(ROOT.length + 1)}`);
