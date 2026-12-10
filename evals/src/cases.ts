// The cases on disk, what each case's container is given, and the judge's input. A case is
// `evals/<pack>/cases/<id>/stage.json` (a StageInput) and `expect.json`; a case that needs a
// repo names a fixture as its `task.repoPath` (`fixtures/golden-task`), copied fresh per run
// without `.golden/`, which holds the reference fixes and hidden tests no model may see.
import { type Effort, EffortId, GuardMode, type BridgeGrant, type McpServerConfig, type EngineId, EvalJudgeAnswer, PACKS, PACK_LIMITS, type PackId, StageInput } from "@hardness/contracts";
import { limitsFor } from "@hardness/domain/pipeline";
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync } from "node:fs";
import { join, sep } from "node:path";

import type { Datapoint } from "@hardness/machine/telemetry";

import { casesOfDatapoints } from "./datasets.ts";
import { type CheckResult, Expect, isRepoCheck, refsOf } from "./expect.ts";
import { RepoSpec, caseCommitNames, placeholdersIn, substitute, withDummies } from "./repo-spec.ts";
import { CHECKOUT_PACKS, fixtureTestCommand } from "./workspace.ts";
import type { JudgeVerdict } from "./grade.ts";

export interface EvalCase {
  id: string;
  pack: PackId;
  input: StageInput;
  expect: Expect;
  /** The case's `mcp/` folder: recorded design-server answers, replayed (never connected) when the case runs. */
  mcpDir?: string;
  /** The case's `mounts/` folder: each subfolder is mounted read-only at `/<name>` (the parity cases' `/evidence`). */
  mountsDir?: string;
  /** The case's folder, where `case:` refs, `files/` and `golden/` are. Absent for a case from a dataset. */
  caseDir?: string;
  /** The case's repo.json: how its repository is built on its fixture. */
  repo?: RepoSpec;
  /** stage.json and expect.json as written, placeholders in place: `resolveCase` fills them once the repository is built. Set when either holds one. */
  raw?: { stage: unknown; expect: unknown };
}

/** The read-only mounts a case's `mounts/` folder asks for. */
export function mountsOf(mountsDir: string | undefined): Array<{ host: string; container: string; readOnly: true }> {
  if (!mountsDir) return [];
  return readdirSync(mountsDir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => ({ host: join(mountsDir, d.name), container: `/${d.name}`, readOnly: true as const }));
}

/** The design tools a pack may be granted: none for a decision pack. */
export const bridgeGrantsOf = (pack: PackId): readonly BridgeGrant[] => {
  const spec = PACKS[pack];
  return spec.kind === "agent" ? spec.access.bridge : [];
};

/** One server per folder of `mcp/`: a replay needs only its name and the tools its `tools.json` lists. */
export function mcpServersOf(mcpDir: string): McpServerConfig[] {
  return readdirSync(mcpDir, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .sort()
    .map((name) => {
      const listed = readJson(join(mcpDir, name, "tools.json"));
      const tools = Array.isArray(listed) ? listed.map((t) => (t as { tool?: unknown }).tool).filter((t): t is string => typeof t === "string") : [];
      return { name, transport: "http", url: "https://replay.invalid/mcp", credential: { kind: "none" }, tools };
    });
}

/** The prefix a case's `task.repoPath` carries when it runs over a fixture repo. */
export const FIXTURE_PREFIX = "fixtures/";
/** What a fixture copy never carries. */
const HIDDEN = /[\\/](\.golden|node_modules|\.git)([\\/]|$)/;

const readJson = (path: string): unknown => JSON.parse(readFileSync(path, "utf8"));

/** Every case of `pack` under `evalsDir` (or the ones named), validated; a bad case throws with its path. */
export function loadCases(evalsDir: string, pack: PackId, only: string[] = []): EvalCase[] {
  const dir = join(evalsDir, pack, "cases");
  const ids = existsSync(dir) ? readdirSync(dir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort() : [];
  const missing = only.filter((id) => !ids.includes(id));
  if (missing.length > 0) throw new Error(`no ${pack} case named ${missing.join(", ")} (have: ${ids.join(", ") || "none"})`);
  return ids.filter((id) => only.length === 0 || only.includes(id)).map((id) => loadCase(join(dir, id), id, pack, join(evalsDir, "..")));
}

const issues = (error: { issues: Array<{ path: PropertyKey[]; message: string }> }) => error.issues.map((i) => `${i.path.map(String).join(".")}: ${i.message}`).join("; ");

function loadCase(where: string, id: string, pack: PackId, repoRoot: string): EvalCase {
  const rawStage = readJson(join(where, "stage.json"));
  const rawExpect = readJson(join(where, "expect.json"));
  const repoFile = join(where, "repo.json");
  let repo: RepoSpec | undefined;
  if (existsSync(repoFile)) {
    const parsed = RepoSpec.safeParse(readJson(repoFile));
    if (!parsed.success) throw new Error(`${where}/repo.json: ${issues(parsed.error)}`);
    repo = parsed.data;
  }
  let stagePlaces, expectPlaces;
  try {
    stagePlaces = placeholdersIn(rawStage);
    expectPlaces = placeholdersIn(rawExpect);
  } catch (error) {
    throw new Error(`${where}: ${(error as Error).message}`);
  }
  const input = StageInput.safeParse(withDummies(rawStage));
  if (!input.success) throw new Error(`${where}/stage.json: ${issues(input.error)}`);
  if (input.data.pack !== pack) throw new Error(`${where}/stage.json: pack ${input.data.pack}, but the case is under ${pack}`);
  const expect = Expect.safeParse(withDummies(rawExpect));
  if (!expect.success) throw new Error(`${where}/expect.json: ${issues(expect.error)}`);
  const mcpDir = join(where, "mcp");
  const mountsDir = join(where, "mounts");
  const fixture = input.data.task.repoPath.startsWith(FIXTURE_PREFIX);
  const names = caseCommitNames(repo);
  const problems: string[] = [];
  const repoChecks = expect.data.checks.filter(isRepoCheck);
  const placed = [...stagePlaces.commits, ...expectPlaces.commits];
  if (!fixture && (repo || repoChecks.length > 0 || placed.length > 0)) problems.push(`repo.json, repository checks and commit placeholders need a fixture repoPath (${FIXTURE_PREFIX}...), not ${JSON.stringify(input.data.task.repoPath)}`);
  for (const name of placed) if (!names.includes(name)) problems.push(`no commit named ${name} (have: ${names.join(", ")})`);
  for (const check of repoChecks) for (const ref of refsOf(check)) if (!names.includes(ref)) problems.push(`a ${check.kind} check names the commit ${ref}, which the case does not have (have: ${names.join(", ")})`);
  if (fixture && repoChecks.some((c) => (c.kind === "run" && c.command === undefined) || (c.kind === "accepted" && c.replay)) && !fixtureTestCommand(join(repoRoot, input.data.task.repoPath))) problems.push(`a run check with no command (or an accepted replay) needs ${input.data.task.repoPath}/.golden/tickets.json with a test command`);
  if (CHECKOUT_PACKS.has(pack) && repoChecks.some((c) => c.kind === "commits" || c.kind === "answerCommit")) problems.push(`${pack} runs as a read-only checkout: it has no commits to check`);
  if (existsSync(mountsDir) && existsSync(join(where, "golden"))) {
    const golden = realpathSync(join(where, "golden"));
    for (const mount of mountsOf(mountsDir)) {
      const real = realpathSync(mount.host);
      if (real === golden || golden.startsWith(`${real}${sep}`) || real.startsWith(`${golden}${sep}`)) problems.push(`mounts/ reaches golden/ (${mount.container}): a golden leg is never mounted`);
    }
  }
  if (problems.length > 0) throw new Error(`${where}: ${problems.join("; ")}`);
  const hasPlaces = placed.length > 0;
  const found: EvalCase = { id, pack, input: input.data, expect: expect.data, caseDir: where, ...(repo ? { repo } : {}), ...(hasPlaces ? { raw: { stage: rawStage, expect: rawExpect } } : {}), ...(existsSync(mountsDir) ? { mountsDir } : {}) };
  if (!existsSync(mcpDir)) return found;
  if (bridgeGrantsOf(pack).length === 0) throw new Error(`${pack} has no design tools: the mcp folder of case ${id} cannot be replayed`);
  return { ...found, mcpDir };
}

/** The diff ranges a case's placeholders ask for (`${diff:a..b}`), as commit names. */
export const diffsAsked = (evalCase: EvalCase): Array<{ from: string; to: string }> => (evalCase.raw ? [...placeholdersIn(evalCase.raw.stage).diffs, ...placeholdersIn(evalCase.raw.expect).diffs] : []);

/** The case with its placeholders filled from the built repository (each commit's sha, each diff's text), parsed again. A case with none is returned as it is. */
export function resolveCase(evalCase: EvalCase, known: { commits: Record<string, string>; diffs: Record<string, string> }): EvalCase {
  if (!evalCase.raw) return evalCase;
  const where = evalCase.caseDir ?? evalCase.id;
  const input = StageInput.safeParse(substitute(evalCase.raw.stage, known));
  if (!input.success) throw new Error(`${where}/stage.json once resolved: ${issues(input.error)}`);
  const expect = Expect.safeParse(substitute(evalCase.raw.expect, known));
  if (!expect.success) throw new Error(`${where}/expect.json once resolved: ${issues(expect.error)}`);
  return { ...evalCase, input: input.data, expect: expect.data };
}

/** The folder mounted at /work for a case: an empty one, or a fresh git repo made from its fixture. */
export function prepareWorktree(input: StageInput, repoRoot: string, runDir: string): string {
  const work = join(runDir, "work");
  mkdirSync(work, { recursive: true });
  const repo = input.task.repoPath;
  if (!repo.startsWith(FIXTURE_PREFIX)) return work;
  const fixture = join(repoRoot, repo);
  if (!existsSync(fixture)) throw new Error(`fixture ${repo} not found under ${repoRoot}`);
  cpSync(fixture, work, { recursive: true, filter: (src) => !HIDDEN.test(src.slice(fixture.length)) });
  if (existsSync(join(work, ".golden"))) throw new Error(`refusing to run: ${work}/.golden survived the copy`);
  const git = (...args: string[]) => execFileSync("git", ["-c", "user.name=evals", "-c", "user.email=evals@example.invalid", "-c", "commit.gpgsign=false", ...args], { cwd: work, stdio: "ignore" });
  git("init", "-q", "-b", input.task.branch || "main");
  git("add", "-A");
  git("commit", "-q", "-m", `seed: ${repo}`);
  return work;
}

/** The case's input as it runs today: on `engine`, with the limits the machine would give it (`limitsFor`: the pack's cap, grown by the
 *  plan's slices, the scenarios, the criteria or the files under review, as the pipeline grows it). */
export function caseInput(input: StageInput, engine: EngineId, effort?: Effort): StageInput {
  const work = { scenarios: input.context.testCases?.length ?? 0, criteria: input.plan?.criteria.length ?? input.task.criteria.length, files: input.context.review?.files.length ?? 0 };
  const { maxTurns, timeoutMs } = limitsFor({ pack: input.pack, slices: input.plan?.slices ?? [], approvals: [], work });
  return { ...input, engine, limits: { maxTurns, timeoutMs }, ...(effort ? { effort } : {}) };
}

/** What the judge reads about one case and one answer: with each deterministic check's result, so it does not grade a check again. */
export function judgeInput(evalCase: EvalCase, answer: unknown, engine: EngineId, checks: CheckResult[], repo?: string): StageInput {
  const { task, plan, decisions, context } = evalCase.input;
  const { maxTurns, timeoutMs } = PACK_LIMITS.eval_judge;
  return {
    schema: 3,
    stage: "eval_judge",
    pack: "eval_judge",
    engine,
    attempt: 1,
    task: { id: `eval-${evalCase.pack}-${evalCase.id}`, title: `Judge ${evalCase.pack}/${evalCase.id}`, description: "", criteria: [], repoPath: "", branch: "", source: null },
    plan: null,
    decisions: [],
    bridge: [],
    priorFindings: [],
    context: {
      projectContext: null,
      eval: {
        pack: evalCase.pack,
        caseId: evalCase.id,
        rubric: evalCase.expect.rubric,
        input: JSON.stringify({ task, plan, decisions, context }, null, 2),
        checks: JSON.stringify(checks.map(({ check, pass, detail }) => ({ check, pass, detail })), null, 2),
        answer: JSON.stringify(answer, null, 2),
        ...(repo ? { repo } : {}),
      },
    },
    limits: { maxTurns, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  };
}

/** The judge's verdict from its run's answer, or why there is none. */
export function verdictOf(answer: unknown, costUsd: number | null): JudgeVerdict {
  const parsed = EvalJudgeAnswer.safeParse(answer);
  if (!parsed.success) return { error: `the judge's answer is off its schema: ${parsed.error.issues.map((i) => `${i.path.join(".")}: ${i.message}`).join("; ")}` };
  return { ...parsed.data, costUsd };
}

/** An engine as a folder or file name: `:` as `-` so it checks out anywhere, `@<effort>` when the run set one. */
export function engineSlug(engine: EngineId, effort?: Effort): string {
  return `${engine.replaceAll(":", "-")}${effort ? `@${effort}` : ""}`;
}

/** Where an engine's baseline for a pack lives: `baselines/<engine>/<pack>.json`, or `baselines/<engine>@<effort>/<pack>.json` for a run at an effort. */
export function baselinePath(evalsDir: string, engine: EngineId, pack: PackId, effort?: Effort): string {
  return join(evalsDir, "baselines", engineSlug(engine, effort), `${pack}.json`);
}

/** `--effort`: low, medium or high; absent means the pack's own. */
export function parseEffort(raw: string | undefined): Effort | undefined {
  if (raw === undefined) return undefined;
  const parsed = EffortId.safeParse(raw);
  if (!parsed.success) throw new Error("--effort must be low, medium or high");
  return parsed.data;
}

/** `--guard`: the tool-call guard's mode for the run: off, log or block. Absent means log, so an eval records what the guard would block and never holds a run. */
export function parseGuard(raw: string | undefined): GuardMode {
  if (raw === undefined) return "log";
  const parsed = GuardMode.safeParse(raw);
  if (!parsed.success) throw new Error("--guard must be off, log or block");
  return parsed.data;
}

/** Cases from a Laminar dataset's datapoints, for grading what a person labelled before it is committed: each parsed with the pack's context schema, a bad one reported and skipped. */
export function datasetCases(pack: PackId, datapoints: Datapoint[]): { cases: EvalCase[]; skipped: Array<{ taskId: string; reason: string }> } {
  const { cases, skipped } = casesOfDatapoints(pack, datapoints);
  return { cases: cases.map((c) => ({ id: c.id, pack, input: c.stage, expect: c.expect })), skipped };
}

/** `--trials`: a whole number from 1 to 20. */
export function parseTrials(raw: string | undefined): number {
  if (raw === undefined) return 1;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 1 || n > 20) throw new Error("--trials must be a whole number from 1 to 20");
  return n;
}
