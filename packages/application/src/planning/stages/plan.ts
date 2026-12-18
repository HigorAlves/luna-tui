// The plan stage, which runs in the test_design state: the planner writes the plan from triage's
// record, the test designer writes the scenarios, the machine lists the criteria no scenario names
// (never asked of a model), and three decision packs judge the result: coverage_check, plan_check
// and risk_score, which runs first. Everything lands in one detail, which opens the one approval.
//
// A ticket triage sent to the fast lane (`record.decision === "fast_lane"`) runs the same stage on
// the fast packs: one designer round, no coverage_check, one plan_check, and the planner's right
// to refuse (`needs_full_plan`). A refusal, or a plan check that cannot tell whether the plan
// fits, plans again on the full path in the same run (`detail.lane`, `detail.laneNote`).
//
// Each pack runs as a sub-run of the stage's own run, under a derived run id (`<runId>-plan`,
// `<runId>-plan-<n>`, `<runId>-tests-<n>`): its own folder and container, not resumable (a
// restart re-runs the stage), and on the pack's own engine, never the stage's.
import { isDocsOnly } from "@hardness/domain/shared";
import {
  CodeMapAnswer,
  type CouncilTurn,
  type DesignContext,
  DesignSpec,
  type DecisionOverrides,
  FACTORY_DEFAULTS,
  Finding,
  type SizeContext,
  type SplitContext,
  type Tokens,
  sumTokens,
  sizeLimits,
  type FactoryConfig,
  PACKS,
  type PlanContext,
  type PlanRisk,
  type PlanStep,
  Risk,
  type Scenario,
  type TestCase,
  type Verdict,
  applyPolicy,
  type Coverage,
  type OnlyTests,
  Plan,
  coverageOf,
  findingPlace,
  limitOrErrorWord,
  isPlainRepoPath,
  planFacts,
  criteriaOf,
  maxRisk,
  planOf,
  riskOf,
} from "@hardness/contracts";

import { cardOf } from "@hardness/domain/shared";
import type { RequiredOwners } from "@hardness/domain/shared";
import type { DesignBudget } from "@hardness/domain/e2e";
import { designSpecDue } from "@hardness/domain/planning";
import { type DecomposeInput, decompositionLoop } from "./decompose.ts";
import type { CandidateRepo } from "../candidate-repos.ts";
import { childRepoOf, inferChildRepos, type PlanStepFiles, planOnlyIn, reposPlanReaches } from "@hardness/domain/pipeline";
import { designRun } from "@application/e2e/stages/design-run.ts";
import { type SizeDecision, sizeAssessment, sizeContextOf, sizeDecisionOf } from "../size-estimate.ts";
import type { GraphLocation } from "@application/graph/graph.ts";
import { type GraphReadiness, graphEscalation, graphSkipped } from "@application/graph/graph-ready.ts";
import { type OwnersState, approvalRule, ownersStateOf, ruleFiles, splitApprovalRule } from "@hardness/domain/pipeline";
import { controlPlaneFiles } from "@hardness/domain/pipeline";
import { approvedScenarios, designSpecOf } from "@hardness/domain/pipeline";
import { approvedBaseline, carryScenarios, foldRound, lostCriteria } from "@hardness/domain/planning";
import { mergeTestChange } from "@hardness/domain/planning";
import { groupsOf, groupsView } from "@hardness/domain/planning";
import { asksWhichRepository, triageVerdicts } from "@hardness/domain/planning";
import { recordIdOf } from "@application/agents/decision-truth.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { isGuardBlocked } from "@application/shared/guard-blocked.ts";

/** Test designer runs per plan: the first, and two more with the criteria it missed. */
export const COVERAGE_ROUNDS = 3;
/** Planner re-runs after plan_check found something wrong. */
export const PLAN_ROUNDS = 2;

/** Questions an answer may leave out (an answer stored before they existed, or an engine that skipped one): the rest is still judged. */
const OPTIONAL_QUESTIONS: Partial<Record<DecisionPackName, string[]>> = { risk_score: ["complexity"], plan_check: ["risk_appropriate"] };

type DecisionPackName = "risk_score" | "coverage_check" | "plan_check";

type CouncilConfig = FactoryConfig["plan"]["council"];

/** Whether the plan council reviews this card: switched on, not on the fast lane, and a high-risk or large card. */
export function councilDue(level: Risk, size: string | undefined, cfg: CouncilConfig, fastLane = false): boolean {
  if (!cfg.enabled || fastLane) return false;
  return level === cfg.on_risk || (size !== undefined && (cfg.on_size as string[]).includes(size.toUpperCase()));
}

const MEMBERS = ["security", "second"] as const;
type Member = (typeof MEMBERS)[number];

export interface PlanDeps {
  /** Runs one pack as a sub-run of this stage: `context` already carries the derived run id. `extra.plan` reaches the pack as `context.plan`. */
  runPack: (pack: "plan" | "plan_fast" | "test_design" | "test_design_fast" | "code_map" | "council_security" | "council_second" | "design_spec", context: StageContext, extra: { plan?: PlanContext; design?: DesignContext }) => Promise<StageResult>;
  /** Runs a decision pack on a plan context and answers its answer; null when no decision can run (agents off, no runtime). Read at call time: main.ts binds it late. */
  decide: ((pack: DecisionPackName, plan: PlanContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null;
  /** The size_estimate decision (full lane only, after risk_score and before the planner): null or absent skips it. `similar` lists the repository's nearest closed cards with a counted diff. */
  size?: {
    decide: ((size: SizeContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null;
    similar?: (task: StageContext["task"], card: { title: string; text: string }) => Promise<{ title: string; added: number; removed: number }[]>;
  };
  /** The split exit (wave 15): when the size verdict is `over`, the decomposer and split_check propose children for a person to approve. Absent, an over-limit plan only carries the flag. */
  split?: {
    decompose: ((context: SplitContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null;
    check: ((context: SplitContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null;
    /** The card's depth: 1, plus one for each card it was split from, up its chain. Absent, 1. */
    depthOf?: (task: StageContext["task"]) => Promise<number>;
    /** How an approval would make the children now: "tickets" when the card's ticket lives in a tracker the machine can write to, else "cards". Absent, "cards". */
    via?: (task: StageContext["task"]) => Promise<"cards" | "tickets">;
  };
  /** The ticket's repositories when its Jira project spans several (candidate-repos.ts); absent or empty, the card is planned in its own repository. */
  repos?: { candidates: (task: StageContext["task"]) => Promise<CandidateRepo[]> };
  /** Each repo's luna.yaml bars for the decisions. */
  /** Whether the repository can get a browser run at all: false when luna.yaml says `qa: none` or the checkout has no web surface, the two
   *  skips of the e2e stage that are known before the change exists. Absent, the designer is told nothing (FT-001). */
  browserChecks?: (repoPath: string | null) => Promise<boolean>;
  policies: { for(repoPath: string | null): Promise<{ decisions: Record<string, DecisionOverrides>; graph?: boolean; factory?: { size?: FactoryConfig["size"]; fast_lane?: FactoryConfig["fast_lane"]; plan: { coverage_rounds: number; plan_check_retries: number; coverage_score_min?: number; approvers?: FactoryConfig["plan"]["approvers"]; council?: Partial<CouncilConfig> }; triage?: FactoryConfig["triage"]; graph?: FactoryConfig["graph"] } }> };
  /** The machine's code graphs: a repo with one (and its luna.yaml `policy.graph` on) gets a code map before the plan. */
  graph?: {
    stampOf(repoPath: string): Promise<unknown | null>;
    /** Where the goal's words point in the graph, with who owns it and how stale the graph is; null when there is none. Seeds the mapper and marks the map. */
    locate?(repoPath: string, text: string, options?: { staleCommits?: number }): Promise<GraphLocation | null>;
    /** Who owns these paths at the default branch (CODEOWNERS); null when the repo has no graph. The fast lane asks it about the plan's own files. */
    /** The files earlier cards declared outside the map, most frequent first (at most twenty); seeds the mapper's shortlist. */
    pastMisses?(repoPath: string): Promise<string[]>;
    owners?(repoPath: string, paths: string[]): Promise<{ owners: RequiredOwners[]; codeowners: boolean; dropped?: number } | null>;
  };
  /** Waits for the repository's code graph (building it when it has none or a stale one); absent, no stage waits. */
  graphReady?: (input: { repoPath: string; signal: AbortSignal; skip: boolean; note?: (text: string) => Promise<void> }) => Promise<GraphReadiness>;
  /** The designer agents (RFC 0013): the card's design reference, whether the repo or a person turned design off, and the design budget. Absent, no spec is asked for. */
  design?: {
    context(task: StageContext["task"]): Promise<{ off: boolean; cardOff: boolean; ref: DesignContext | null }>;
    budget?: (taskId: string) => Promise<DesignBudget>;
  };
  log?: (line: string) => void;
}

type Judged = { verdict: Verdict | "skipped"; problems: string[]; answer: Record<string, unknown> | null; recordId?: string; verdicts?: Record<string, Verdict> };

const score = (answer: Record<string, unknown>, question: string): number => Number((answer[question] as { score?: number } | undefined)?.score ?? 0);
const flag = (answer: Record<string, unknown>, question: string): boolean | null => {
  const value = (answer[question] as { value?: boolean } | undefined)?.value;
  return typeof value === "boolean" ? value : null;
};

/** What a decision's answer says is wrong, whatever its confidence: a confident "no" is a finding too. */
function problemsOf(pack: DecisionPackName, answer: Record<string, unknown>, level?: string): string[] {
  if (pack === "coverage_check") {
    return [
      ...(flag(answer, "pins") === false ? ["the scenarios do not each pin the criterion they name"] : []),
      ...(flag(answer, "untestable") === true ? ["a criterion is written so that no scenario could prove it"] : []),
      ...(score(answer, "redundancy") >= 1.5 ? ["most scenarios restate one check"] : []),
    ];
  }
  if (pack === "plan_check") {
    return [
      ...(score(answer, "fits_record") < 0.5
        ? ["the plan check found that the plan builds something other than the record's goal, or far more"]
        : score(answer, "fits_record") < 1.5
          ? ["the plan check found that the plan misses part of the record's goal or adds work nobody asked for"]
          : []),
      ...(flag(answer, "risk_appropriate") === false
        ? [`the plan check found the plan not appropriate to its ${level ?? "given"} risk${level === "high" ? ": a high-risk plan keeps its steps small and, when it moves data or changes a shared contract, names a migration or a flag strategy" : ""}`]
        : []),
    ];
  }
  return [];
}

/** What each plan_check question asks, as the end of "the plan check was not sure whether ...". */
const PLAN_CHECK_DOUBT: Record<string, string> = {
  fits_record: "the plan builds what the record's goal asks, no more and no less",
  risk_appropriate: "the plan is appropriate to its risk level",
};

/** One line for each question the judge was unsure of (its verdict is `ask`): the planner learns which question, not a guess at one. */
function doubtsOf(judged: Judged): string[] {
  const unsure = Object.entries(judged.verdicts ?? {}).filter(([, verdict]) => verdict === "ask").map(([name]) => `the plan check was not sure whether ${PLAN_CHECK_DOUBT[name] ?? `the plan passes its check "${name}"`}`);
  return unsure.length > 0 ? unsure : ["the plan check was not sure about the plan"];
}

/** The designer's view of a design spec: one entry per frame, with its states. The tokens, the components and the notes stay with the planner. */
const framesOf = (spec: DesignSpec): { frames: NonNullable<PlanContext["frames"]> } => ({
  frames: spec.frames.map((f) => ({ id: f.id, name: f.name, viewport: f.viewport ? `${f.viewport.width}x${f.viewport.height}` : null, states: f.states.map((st) => st.state) })),
});

/** Sums the sub-runs' facts the stage reports: events and artifacts in order, usage added, the last run's own run facts. */
function combine(results: StageResult[]): Pick<StageResult, "events" | "artifacts" | "usage" | "run" | "workspace"> {
  const events = results.flatMap((r) => r.events ?? []);
  const artifacts = results.flatMap((r) => r.artifacts ?? []);
  const used = results.filter((r) => r.usage);
  const sum = (key: "turns" | "costUsd") => used.reduce<number | null>((total, r) => (r.usage![key] === null ? total : (total ?? 0) + r.usage![key]!), null);
  const tokens = used.reduce<Tokens | null>((total, r) => sumTokens(total, r.usage!.tokens), null);
  const run = results.reduce<StageResult["run"]>((last, r) => (r.run ? { ...last, ...r.run } : last), undefined);
  const workspace = results.find((r) => r.workspace)?.workspace;
  return {
    ...(events.length ? { events } : {}),
    ...(artifacts.length ? { artifacts } : {}),
    ...(used.length ? { usage: { turns: sum("turns"), costUsd: sum("costUsd"), ...(tokens ? { tokens } : {}) } } : {}),
    ...(run ? { run } : {}),
    ...(workspace ? { workspace } : {}),
  };
}

/** A person's comment as one line, at most 2,000 characters. */
const flatNote = (text: string): string => text.replace(/\s+/g, " ").trim().slice(0, 2000);

const strings = (value: unknown): string[] => (Array.isArray(value) ? value.map(String) : []);

/** The plan the council reads: the brief, the steps (else the slices) with their files and what each is done when, then assumptions, rollback, migration and flags. */
function councilPlanText(plan: { brief: string; assumptions: string[]; slices: PlanContext["slices"]; rollback?: string }, extras: { steps?: PlanStep[]; outOfScope: string[]; migration?: string; flags?: string[] }): string {
  const steps = extras.steps ?? plan.slices;
  const lines = steps.map((s, i) => {
    const step = s as { title?: string; est_loc?: number; files?: string[]; touchpoints?: string[]; done_when?: string[]; acceptance?: string[] };
    return `${i + 1}. ${step.title ?? "(untitled)"} (~${step.est_loc ?? "?"} LOC; files ${(step.files ?? step.touchpoints ?? []).join(", ") || "?"}): ${(step.done_when ?? step.acceptance ?? []).join("; ") || "(no done_when)"}`;
  });
  return [
    plan.brief,
    ...lines,
    ...(plan.assumptions.length ? [`Assumptions: ${plan.assumptions.join("; ")}`] : []),
    ...(extras.outOfScope.length ? [`Out of scope: ${extras.outOfScope.join("; ")}`] : []),
    ...(extras.migration ? [`Migration: ${extras.migration}`] : []),
    ...(extras.flags?.length ? [`Flags: ${extras.flags.join(", ")}`] : []),
    ...(plan.rollback ? [`Rollback: ${plan.rollback}`] : []),
  ].join("\n");
}

export function planStage(deps: PlanDeps): StageRunner {
  const log = deps.log ?? ((line: string) => console.warn(line));
  return async (context) => {
    const { task } = context;
    const results: StageResult[] = [];
    let testRuns = 0;
    let planRuns = 0;
    // The repo's luna.yaml `plan.coverage_rounds` and `plan.plan_check_retries`; the diagram's defaults equal the constants below.
    const repoPlan = (await deps.policies.for(task.repoPath)).factory?.plan;
    const coverageRounds = repoPlan?.coverage_rounds ?? COVERAGE_ROUNDS;
    const coverageBar = repoPlan?.coverage_score_min ?? FACTORY_DEFAULTS.plan.coverage_score_min;
    const planCheckRetries = repoPlan?.plan_check_retries ?? PLAN_ROUNDS;

    /** A sub-run's context: a derived run id, nothing that ties it to the stage's own container or engine. */
    const sub = (suffix: string): StageContext => ({ ...context, runId: `${context.runId}-${suffix}`, started: undefined, resume: undefined, engine: undefined });
    /** Whether the repository never gets a browser run, asked once per stage: an `e2e` scenario there is proved by no stage (FT-001). A failed check says nothing. */
    let browserNone: Promise<boolean> | null = null;
    const noBrowser = (): Promise<boolean> =>
      (browserNone ??= deps.browserChecks ? deps.browserChecks(task.repoPath ?? null).then((can) => !can, () => false) : Promise.resolve(false));
    /** The stage ends as the sub-run did (needs_input, a failure, a usage limit), with what ran so far. */
    const ended = (result: StageResult): StageResult => ({ ...result, ...combine([...results, result]) });

    /** The plan gate's own keys an approved plan carries over into a narrow test change; the gate's bookkeeping (approver names, the old reason, decision records) is not one. */
    const CARRIED = ["brief", "criteria", "assumptions", "slices", "rollback", "plan", "planIssues", "planNotes", "groups", "riskRaised", "risk", "approvalRule", "ruleOwners", "verdicts", "size", "design", "council", "map", "mapNote", "lane", "laneNote", "settledByCouncil"] as const;
    /** A narrow test change: Build named locked tests, and the designer is asked about their scenarios alone. The answer is merged into the approved scenarios; the plan, its
     *  steps, every id and every other scenario stay as approved, so the slice ledger and the tests commit still match. `why` when it cannot be done safely: the full re-plan runs. */
    const narrowChange = async (only: OnlyTests): Promise<{ result: StageResult } | { why: string }> => {
      const gate = context.approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision === "approved");
      const parsedPlan = gate && gate.requested.outcome === undefined ? Plan.safeParse(gate.requested.plan) : null;
      const approved = parsedPlan?.success ? approvedScenarios(context.approvals) : [];
      if (!gate || approved.length === 0) return { why: "the approved plan has no plan document and scenarios to merge into" };
      const requested = gate.requested;
      const criteria = strings(requested.criteria);
      const touchpoints = (Array.isArray(requested.slices) ? (requested.slices as Array<{ touchpoints?: unknown }>) : []).flatMap((sl) => (Array.isArray(sl.touchpoints) ? sl.touchpoints.map(String) : []));
      testRuns += 1;
      // The frames come from the spec the gate was approved with: the design step has not run in a narrow change, and a scenario that cites a frame keeps it.
      const approvedSpec = designSpecOf(context.approvals);
      const designed = await deps.runPack("test_design", sub(`tests-${testRuns}`), { plan: { ...(isDocsOnly(touchpoints) ? { docsOnly: true } : {}), record: task.record ?? null, brief: "", criteria, ...(parsedPlan?.success ? { criteria_ids: parsedPlan.data.acceptance_criteria } : {}), assumptions: [], slices: [], cases: approved, round: 1, replan: context.replan!, ...(approvedSpec ? framesOf(approvedSpec) : {}), ...((await noBrowser()) ? { browser: "none" as const } : {}) } });
      if (designed.outcome !== "pass") return { result: ended(designed) };
      results.push(designed);
      const answered = ((designed.detail?.cases as Scenario[] | undefined) ?? []).filter((c) => c && typeof c === "object");
      const names = Array.isArray(designed.detail?.replaces) ? designed.detail.replaces : [];
      const merged = mergeTestChange({ approved, only, replacements: answered.map((scenario, at) => ({ replaces: typeof names[at] === "string" ? (names[at] as string) : null, scenario })) });
      if (!merged.ok) return { why: merged.why };
      const untestable = strings((requested.coverageReport as { untestable?: unknown } | undefined)?.untestable);
      const report = coverageOf(criteriaOf(criteria), merged.cases, { untestable });
      const bar = repoPlan?.coverage_score_min ?? FACTORY_DEFAULTS.plan.coverage_score_min;
      const carried = Object.fromEntries(CARRIED.filter((key) => requested[key] !== undefined).map((key) => [key, requested[key]]));
      const changedCount = merged.change.scenarios.length;
      return {
        result: {
          outcome: "pass",
          ...combine(results),
          detail: {
            ...carried,
            summary: `test change: ${changedCount} ${changedCount === 1 ? "scenario" : "scenarios"} changed (${merged.change.scenarios.map((c) => c.id).join(", ")}); the plan, its steps and every other scenario are as approved`,
            cases: merged.cases,
            coverageReport: { score: report.score, bar, gaps: report.gaps, thin: report.thin, untestable: report.untestable, open: [], per: report.per.map((p) => ({ id: p.criterion.id, text: p.criterion.text, scenarios: p.scenarios, types: p.types })) },
            // A re-plan keeps its evidence on the gate: it is why a clock never approves this plan.
            replan: { raised_by: context.replan!.raised_by, reason: context.replan!.reason },
            testChange: merged.change,
            decisions: {},
            flagged: [],
            rounds: { tests: testRuns, plan: 0 },
          },
        },
      };
    };
    let narrowRefused: string | undefined;
    if (context.replan?.only_tests) {
      const { only_tests: only, ...rest } = context.replan;
      const narrow = await narrowChange(only);
      if ("result" in narrow) return narrow.result;
      narrowRefused = narrow.why;
      log(`plan stage: narrow test change refused for task ${task.id}: ${narrow.why}`);
      context = { ...context, replan: rest };
    } else if (context.replan?.narrow_refused) {
      // The machine refused the narrow path before this stage ran (no scenario of the approved plan resolved): same log, same flag.
      const { narrow_refused: why, ...rest } = context.replan;
      narrowRefused = why;
      log(`plan stage: narrow test change refused for task ${task.id}: ${why}`);
      context = { ...context, replan: rest };
    }

    const judge = async (pack: DecisionPackName, plan: PlanContext): Promise<Judged> => {
      if (!deps.decide) return { verdict: "skipped", problems: [], answer: null };
      try {
        const answer = await deps.decide(pack, plan, task.repoPath);
        const overrides = (await deps.policies.for(task.repoPath)).decisions[pack];
        // An answer stored before a question existed, or from an engine that left an optional one out, is judged on what it has:
        // risk_score's complexity is advice, and its absence must not cost the card its risk score.
        const asked = PACKS[pack];
        const optional = OPTIONAL_QUESTIONS[pack] ?? [];
        const questions = Object.fromEntries(Object.entries(asked.questions).filter(([name]) => !optional.includes(name) || answer[name] !== undefined));
        const { overall, verdicts } = applyPolicy({ questions, policy: asked.policy }, answer, overrides);
        const problems = problemsOf(pack, answer, plan.risk?.level);
        const recordId = recordIdOf(answer);
        return { verdict: overall === "proceed" && problems.length > 0 ? "flag" : overall, problems, answer, verdicts, ...(recordId ? { recordId } : {}) };
      } catch (error) {
        log(`plan stage: ${pack} skipped for task ${task.id}: ${error instanceof Error ? error.message : String(error)}`);
        return { verdict: "skipped", problems: [], answer: null };
      }
    };

    // No card plans without its repository's graph: the first card of a repository builds it and waits; a graph that cannot be built is an environment problem.
    if (task.repoPath && deps.graphReady) {
      const ready = await deps.graphReady({ repoPath: task.repoPath, signal: context.signal, skip: graphSkipped(context.approvals), ...(context.note ? { note: context.note } : {}) });
      if (ready.state === "failed") return graphEscalation(ready.reason);
    }
    // The code map opens the stage when the repo has a graph. It is advice: a failed run is logged and the stage plans without one.
    // The machine first matches the goal against the graph (a script, `locate`) and hands the shortlist to the mapper, which confirms it and gives
    // each file a role. The fast lane stops at `locate`: no agent, no impact walk; its map is what locate found, every file to change.
    // A fast lane that turns into a full plan runs the agent then, in the same stage run.
    let map: CodeMapAnswer | null = null;
    let mapNote: string | undefined = "the repo has no code graph, so there is no code map";
    let located: GraphLocation | null = null;
    const graphOn = async () => Boolean(task.repoPath && deps.graph && (await deps.policies.for(task.repoPath)).graph !== false && (await deps.graph.stampOf(task.repoPath!)));
    const locateGoal = async (): Promise<GraphLocation | null> => {
      const repoConfig = (await deps.policies.for(task.repoPath)).factory;
      return deps.graph?.locate
        ? await deps.graph.locate(task.repoPath!, `${task.title}\n${task.description}`, { staleCommits: repoConfig?.graph?.stale_commits ?? FACTORY_DEFAULTS.graph.stale_commits }).catch((error: unknown) => {
            log(`plan stage: locate skipped for task ${task.id}: ${error instanceof Error ? error.message : String(error)}`);
            return null;
          })
        : null;
    };
    const mapFromLocate = (found: GraphLocation): CodeMapAnswer | null =>
      found.files.length === 0
        ? null
        : capMap({ components: found.components, files: found.files.map((path) => ({ path, role: "change" as const })), entry_points: [], owners: [...new Set(found.owners.flatMap((o) => o.owners))], confidence: found.confidence, stale: found.stale, behind: found.behind });
    /** What the machine stores of a map: the first 40 files and entry points, plain repo-relative paths only (what is not is kept by name for the plan check). Truncates, never rejects. */
    const MAP_CAP = 40;
    const capMap = (m: CodeMapAnswer): CodeMapAnswer => {
      const files = m.files.filter((f) => isPlainRepoPath(f.path));
      const entry = m.entry_points.filter((e) => isPlainRepoPath(e));
      const dropped = [...m.files.filter((f) => !isPlainRepoPath(f.path)).map((f) => f.path), ...m.entry_points.filter((e) => !isPlainRepoPath(e))].map((p) => p.replace(/\s+/g, " ").slice(0, 100));
      return { ...m, files: files.slice(0, MAP_CAP), entry_points: entry.slice(0, MAP_CAP), ...(dropped.length || m.dropped?.length ? { dropped: [...new Set([...(m.dropped ?? []), ...dropped])] } : {}) };
    };
    const mapWithAgent = async (found: GraphLocation | null) => {
      const missed = (await deps.graph?.pastMisses?.(task.repoPath!).catch(() => [])) ?? [];
      const shortlist =
        found || missed.length > 0
          ? { files: [...new Set([...(found?.files ?? []), ...missed])], symbols: found?.symbols ?? [], components: found?.components ?? [], owners: found ? [...new Set(found.owners.flatMap((o) => o.owners))] : [] }
          : undefined;
      const mapped = await deps.runPack("code_map", sub("map"), shortlist ? { plan: { record: task.record ?? null, brief: "", criteria: task.criteria, assumptions: [], slices: [], shortlist } } : {});
      results.push(mapped);
      const parsed = CodeMapAnswer.safeParse(mapped.detail?.map);
      if (mapped.outcome === "pass" && parsed.success) {
        // The machine, not the agent, says whether the graph the map came from is stale.
        map = capMap({ ...parsed.data, ...(found ? { stale: found.stale, behind: found.behind } : {}) });
        // CODEOWNERS is a fact the machine reads; the mapper's own list (git history) stays only when the repository has no such file.
        const owned = await deps.graph?.owners?.(task.repoPath!, map.files.map((f) => f.path)).catch(() => null);
        if (owned?.codeowners) map = { ...map, owners: [...new Set(owned.owners.flatMap((o) => o.owners))] };
        mapNote = undefined;
      } else {
        map = null;
        mapNote = "the code map could not be made, so the plan was written without one";
        log(`plan stage: code_map skipped for task ${task.id}: ${mapped.outcome === "pass" ? "no usable map" : String(mapped.detail?.error ?? mapped.outcome)}`);
      }
    };
    let fastFirst = task.record?.decision === "fast_lane";
    if (await graphOn()) {
      located = await locateGoal();
      if (fastFirst) {
        map = located ? mapFromLocate(located) : null;
        mapNote = map ? undefined : "the fast lane found no file the code graph names, so there is no code map";
      } else await mapWithAgent(located);
    }
    /** The fast lane plans in full: the code map agent runs now, over what locate found. */
    const fullMap = async () => {
      if (fastFirst && (await graphOn())) await mapWithAgent(located);
      fastFirst = false;
    };
    const mapPart = () => (map ? { map } : {});
    const candidates = (await deps.repos?.candidates(task).catch(() => [])) ?? [];
    const reposPart = () => (candidates.length > 1 ? { repos: candidates.map((c) => ({ slug: c.slug, folders: c.folders, ...(c.kind ? { kind: c.kind } : {}) })) } : {});
    /** One retry per stage run for a planner or designer that asks which repository of the board the ticket belongs in (GATHERAPP-6). */
    let repoRetried = false;
    /** The note for the planner when a pack's questions ask which repository to use; null keeps the question for the person. */
    const repoQuestion = (pack: string, result: StageResult): string | null => {
      if (repoRetried || result.outcome !== "needs_input" || candidates.length < 2) return null;
      const text = questionText(result.detail);
      if (!asksWhichRepository({ current: task.repoPath, candidates: candidates.map(({ slug, path }) => ({ slug, path })), text })) return null;
      repoRetried = true;
      return `${pack} asked which repository the ticket belongs in: "${flatNote(text)}". Do not ask that. Read "The ticket's repositories" and name in repos[] each repository whose code the criteria need. When that code is only in another listed repository, name only that one: the machine moves the card there and plans it again.`;
    };

    // risk_score runs before the plan, on the record and the code map: the planner writes for the risk it is given.
    const riskJudged = await judge("risk_score", { record: task.record ?? null, brief: "", criteria: task.criteria, assumptions: [], slices: [], ...mapPart() });
    const answer = riskJudged.answer;
    const scores = answer ? { blast_radius: score(answer, "blast_radius"), reversibility: score(answer, "reversibility"), data_sensitivity: score(answer, "data_sensitivity") } : {};
    const complexity = (answer?.complexity as { choice?: string } | undefined)?.choice;
    // The decision may raise the risk above triage's grade, never lower it: one small-model call must not drop the second approver.
    const graded: Risk = task.record?.risk ?? "medium";
    const scored = answer ? riskOf(answer as Parameters<typeof riskOf>[0]) : null;
    let level: Risk = scored ? maxRisk(scored.level, graded) : graded;
    let risk: PlanRisk = { level, machine: level, ...(scored ? { product: scored.product, scores } : { scores }), ...(complexity === "S" || complexity === "M" || complexity === "L" || complexity === "XL" ? { complexity } : {}) };
    // A person's raised risk at an earlier plan gate (changes requested, a plan found wrong) is the floor of this one: it applied then and does not lapse.
    const earlier = context.approvals.findLast((a) => a.kind === "awaiting_approval" && (a.requested.overrides as { risk?: { applied?: unknown } } | null | undefined)?.risk?.applied === true);
    const raisedTo = Risk.safeParse((earlier?.requested.overrides as { risk?: { level?: unknown } } | undefined)?.risk?.level);
    if (raisedTo.success && raisedTo.data !== level) {
      level = maxRisk(level, raisedTo.data);
      risk = { ...risk, level, machine: level };
    }
    // A part of a split is never scored below its origin: the floor is the origin's level, applied whatever the decision said.
    let floorRaised: string | undefined;
    const floor = cardOf(task).riskFloor;
    if (floor && maxRisk(level, floor) !== level) {
      level = maxRisk(level, floor);
      risk = { ...risk, level, machine: level };
      floorRaised = `its origin was scored ${floor}`;
    }
    const riskPart = { risk };
    // A plan found wrong in Build, Verify or review comes back with its evidence: the planner's alone.
    const replanPart = context.replan ? { replan: context.replan } : {};

    // size_estimate runs on the full lane, on the record and the code map, before the planner. What it says is read only when `est_loc` is sure; the plan's own sum rules once there is a plan.
    const sizeLimit = sizeLimits((await deps.policies.for(task.repoPath)).factory?.size ?? FACTORY_DEFAULTS.size);
    let sizeDecision: SizeDecision | null = null;
    let sizeRecordId: string | undefined;
    if (deps.size?.decide && task.record?.decision !== "fast_lane") {
      try {
        const similar = (await deps.size.similar?.(task, { title: task.title, text: task.description }).catch(() => [])) ?? [];
        const sizeContext = sizeContextOf({ title: task.title, text: task.description, criteria: task.criteria, files: map?.files.map((f) => ({ path: f.path, ...(f.role ? { role: f.role } : {}) })) ?? [], symbols: map?.entry_points ?? [], similar, limits: sizeLimit });
        const sized = await deps.size.decide(sizeContext, task.repoPath);
        const asked = PACKS.size_estimate;
        const { verdicts } = applyPolicy({ questions: asked.questions, policy: asked.policy }, sized, (await deps.policies.for(task.repoPath)).decisions.size_estimate);
        sizeDecision = sizeDecisionOf(sized, { sure: verdicts.est_loc === "proceed", reviewableSure: verdicts.reviewable === "proceed" });
        sizeRecordId = recordIdOf(sized);
      } catch (error) {
        log(`plan stage: size_estimate skipped for task ${task.id}: ${error instanceof Error ? error.message : String(error)}`);
      }
    }

    // A person's recorded answer, never the machine's: an approved plan gate that carries `keepWhole` lifts the size guard for every later plan of the card.
    const keptWhole = context.approvals.some((a) => a.kind === "awaiting_approval" && a.decision === "approved" && a.response?.keepWhole === true);
    // What a person said when they sent a split back, handed to the next set of rounds.
    const lastGate = context.approvals.findLast((a) => a.kind === "awaiting_approval" && a.decision !== null);
    const sentBackNote = lastGate && lastGate.decision === "sent_back" && (lastGate.requested.outcome === "split" || lastGate.requested.outcome === "split_failed") && lastGate.reason ? flatNote(lastGate.reason) : undefined;
    const sizeRecords = (extra: Record<string, string | undefined> = {}) =>
      Object.fromEntries(Object.entries({ risk_score: riskJudged.recordId, size_estimate: sizeRecordId, ...extra }).filter((e): e is [string, string] => typeof e[1] === "string"));
    /** What the design spec step found, for the gate and for phase 3: the reference, the spec (null when planned without one) and why. */
    let designPart: { ref: DesignContext | null; spec: DesignSpec | null; note?: string } | undefined;
    /** The stage ends here: the change is over the hard limit, so the gate gets a split to read (or the reason there is none), and no plan. Nothing is made. */
    const splitExit = async (size: ReturnType<typeof sizeAssessment>["size"], flags: string[], planSteps: NonNullable<DecomposeInput["planSteps"]> = [], repos: CandidateRepo[] = []): Promise<StageResult> => {
      const split = deps.split!;
      const depth = (await split.depthOf?.(task)) ?? 1;
      let reason: string | undefined;
      if (depth >= sizeLimit.depth) reason = `this card is itself part of a split (depth ${depth} of at most ${sizeLimit.depth - 1}); a part is not split again`;
      else if (sizeLimit.maxChildren < 2) reason = "the repository's size.max_children leaves no room for a split";
      else if (sizeLimit.maxRounds < 1) reason = "the repository's size.max_rounds allows no round to look for a split";
      else if (!split.decompose) reason = "no decomposer can run";
      const looked =
        reason === undefined
          ? await decompositionLoop(
              {
                decompose: (c) => split.decompose!(c, task.repoPath),
                check: split.check ? (c) => split.check!(c, task.repoPath) : null,
                bars: (await deps.policies.for(task.repoPath)).decisions.split_check,
                log: (line) => log(`plan stage: task ${task.id}: ${line}`),
              },
              {
                origin: { title: task.title, text: task.description, criteria: criteriaOf(task.criteria).map((c) => ({ id: c.id, text: c.text })) },
                files: map?.files.map((f) => ({ path: f.path, ...(f.role ? { role: f.role } : {}) })) ?? [],
                limits: sizeLimit,
                ...(sentBackNote ? { note: sentBackNote } : {}),
                ...(planSteps.length > 0 ? { planSteps } : {}),
                ...(repos.length > 0 ? { repos: repos.map((r) => r.slug), repoFacts: repos.map((r) => ({ slug: r.slug, folders: r.folders, ...(r.kind ? { kind: r.kind } : {}) })) } : {}),
              },
            )
          : null;
      const ok = looked?.ok === true;
      const objections = looked?.ok ? (looked.objections ?? []) : [];
      const detail: Record<string, unknown> = {
        outcome: ok ? "split" : "split_failed",
        summary: `${
          repos.length > 0
            ? ok
              ? `this change spans ${repos.length} repositories: split into ${looked.children.length} changes`
              : "this change spans several repositories and no valid split was found"
            : ok
              ? `this change is over the size limit: split into ${looked.children.length} changes`
              : "this change is over the size limit and no valid split was found"
        }${ok && objections.length > 0 ? ". The split check objects: read why before you approve" : ""}`,
        ...(!ok ? { reason: reason ?? (looked as { reason: string }).reason } : {}),
        ...(looked
          ? { split: { ...(looked.ok ? { children: inferChildRepos(looked.children, repos.map((r) => r.slug), repos.find((r) => r.path === task.repoPath)?.slug ?? null, Object.fromEntries(repos.map((r) => [r.slug, r.folders]))), rounds: looked.rounds, judged: looked.judged, ...(objections.length > 0 ? { issues: objections } : {}), via: repos.length > 0 ? "cards" : ((await split.via?.(task).catch(() => "cards" as const)) ?? "cards") } : { children: looked.children, issues: looked.issues, rounds: looked.rounds }), ...(repos.length > 0 ? { repos: repos.map(({ slug, path, folders, kind }) => ({ slug, path, folders, ...(kind ? { kind } : {}) })) } : {}) } }
          : { split: { children: [], issues: [], rounds: 0 } }),
        size,
        risk,
        // Who may approve (to split, or to keep the card whole): the rule of a plan at the origin's level, read again at the tap.
        approvalRule: splitApprovalRule(level, repoPlan?.approvers ?? FACTORY_DEFAULTS.plan.approvers),
        ...(map ? { map } : {}),
        ...(mapNote ? { mapNote } : {}),
        decisions: sizeRecords({ split_check: looked?.ok ? looked.recordId : undefined }),
        ...(designPart ? { design: designPart } : {}),
        flagged: [...flags, ...objections.map((o) => `The split check objects: ${o}`)],
        lane,
        rounds: { tests: testRuns, plan: planRuns },
      };
      return { outcome: "pass", ...combine(results), detail };
    };
    let lane: "fast" | "full" = task.record?.decision === "fast_lane" ? "fast" : "full";
    let laneNote: string | undefined;
    // Over the hard limit by the estimate alone: the planner never runs.
    const earlySize = sizeAssessment({ decision: sizeDecision, planned: null, limits: sizeLimit });
    if (deps.split && !keptWhole && earlySize.size.verdict === "over") return splitExit(earlySize.size, earlySize.flags);
    // The design spec (RFC 0013): before the planner, on a UI card or a card with a design reference. Advice: a failed run plans without it.
    let designSpec: DesignSpec | null = null;
    if (deps.design) {
      const { off, cardOff, ref } = await deps.design.context(task);
      const due = designSpecDue({ off, cardOff, typeOfWork: task.record?.typeOfWork, ref, lane });
      if (due.due) {
        const { result } = await designRun({ ...(deps.design.budget ? { budget: deps.design.budget } : {}) }, context, "design_spec", () => deps.runPack("design_spec", sub("design"), { ...(ref ? { design: ref } : {}) }));
        if ((result.outcome === "escalated" && result.detail?.escalation === "design_budget") || isGuardBlocked(result)) return ended(result);
        results.push(result);
        const parsed = DesignSpec.safeParse(result.detail?.answer);
        designSpec = result.outcome === "pass" && parsed.success ? parsed.data : null;
        designPart = { ref, spec: designSpec, ...(designSpec ? {} : { note: `planned without a design spec: ${result.outcome === "pass" ? "its answer did not parse" : String(result.detail?.error ?? result.outcome)}` }) };
      }
    }
    const specPart = designSpec ? { designSpec } : {};
    const framesPart = designSpec ? framesOf(designSpec) : {};
    /** Planner runs on the current lane: the re-run cap counts from the last switch. */
    let planRunsOnLane = 0;
    /** Why the fast plan's owners could not be checked, when they could not; stays on the gate. */
    let ownersFlag: string | undefined;
    let ownersRechecked = false;
    /** The stage moves to the full path: the fast lane's plan is dropped, and the full planner starts from the record. */
    const goFull = async (note: string) => {
      await fullMap();
      ownersFlag = undefined;
      lane = "full";
      laneNote = note;
      planRunsOnLane = 0;
      review = undefined;
      plan = undefined;
      extras = { outOfScope: [] };
      flagged.clear();
    };

    let review: string[] | undefined;
    let plan: { brief: string; criteria: string[]; assumptions: string[]; slices: PlanContext["slices"]; rollback?: string; summary?: string } | undefined;
    /** What the v2.2 planner wrote beside the slices: the steps with their files and done-when, out of scope, migration, flags. */
    let extras: { steps?: PlanStep[]; outOfScope: string[]; migration?: string; flags?: string[]; repos?: string[] } = { outOfScope: [] };
    let cases: TestCase[] = [];
    let gaps: string[] = [];
    /** What coverage found wrong with the last scenarios, told to the designer's next round and shown at the gate when rounds ran out. */
    let notes: string[] = [];
    let planIssues: string[] = [];
    let planNotes: string[] = [];
    /** What a re-planned plan says it changed from the one found wrong. */
    let changed: string | undefined;
    let finalPlan: ReturnType<typeof planOf> | undefined;
    let report: Coverage = coverageOf([], []);
    let coverage: Judged = { verdict: "skipped", problems: [], answer: null };
    let planCheck: Judged = { verdict: "skipped", problems: [], answer: null };
    const flagged = new Set<string>();
    if (narrowRefused) flagged.add(`replan: the narrow test change refused (${narrowRefused}); planned in full`);

    /** The plan a planner run wrote: what it changed, the v2.2 extras beside the slices, and the plan itself. A re-run for the council keeps the criteria it was given. */
    const adopt = (d: Record<string, unknown>, criteria?: string[]) => {
      if (typeof d.changed === "string") changed = d.changed;
      extras = {
        ...(Array.isArray(d.steps) ? { steps: d.steps as PlanStep[] } : {}),
        outOfScope: strings(d.outOfScope),
        ...(typeof d.migration === "string" ? { migration: d.migration } : {}),
        ...(Array.isArray(d.flags) ? { flags: strings(d.flags) } : {}),
        ...(Array.isArray(d.repos) ? { repos: strings(d.repos) } : {}),
      };
      return {
        brief: typeof d.brief === "string" && d.brief ? d.brief : String(d.summary ?? ""),
        criteria: criteria ?? (strings(d.criteria).length ? strings(d.criteria) : task.criteria),
        assumptions: strings(d.assumptions),
        slices: Array.isArray(d.slices) ? (d.slices as PlanContext["slices"]) : [],
        ...(typeof d.rollback === "string" ? { rollback: d.rollback } : {}),
        ...(typeof d.summary === "string" ? { summary: d.summary } : {}),
      };
    };
    /** The one other repository of the board the current plan is entirely for: its steps reach only that one, or it is the only one named. */
    const homeOf = (): string | null => {
      if (candidates.length < 2 || !plan) return null;
      const slugs = candidates.map((c) => c.slug);
      const own = candidates.find((c) => c.path !== null && c.path === task.repoPath)?.slug ?? null;
      const named = new Set((extras.repos ?? []).map((r) => childRepoOf({ repo: r }, slugs)).filter((r): r is string => r !== null));
      const onlyNamed = named.size === 1 ? [...named][0]! : null;
      return planOnlyIn((extras.steps ?? plan.slices) as PlanStepFiles[], slugs, own) ?? (onlyNamed && own && onlyNamed.toLowerCase() !== own.toLowerCase() ? onlyNamed : null);
    };
    /** The decomposer cuts along the plan's own steps when it can: they are passed with their files and estimates. */
    const splitStepsOf = (): NonNullable<DecomposeInput["planSteps"]> =>
      (extras.steps ?? plan?.slices ?? []).map((st) => {
        const step = st as { description?: string; title?: string; files?: string[]; touchpoints?: string[]; est_loc?: number };
        return { description: step.description ?? step.title ?? "(untitled)", files: step.files ?? step.touchpoints ?? [], est_loc: step.est_loc ?? 0 };
      });
    /** A plan that changes two or more of the ticket's repositories is cut into one part per repository, whatever its size. The planner can
     *  also write steps that reach another repository (a file under `gatherapi/`) without naming it in `repos`: the card works in its own
     *  checkout only, so such a plan is cut too. It runs before test design: a test designer in the card's own repository sees only part of
     *  the plan and would stop the stage with a question first (GATHERAPP-6). A plan entirely for one other repository moves the card
     *  instead (`homeOf`), and a person who kept the card whole keeps it whole. Null: no cut. */
    const repoSplit = (): Promise<StageResult> | null => {
      if (!deps.split || keptWhole || candidates.length < 2 || !plan) return null;
      const slugs = candidates.map((c) => c.slug);
      const named = new Set((extras.repos ?? []).map((r) => childRepoOf({ repo: r }, slugs)).filter((r): r is string => r !== null));
      const ownSlug = candidates.find((c) => c.path !== null && c.path === task.repoPath)?.slug ?? null;
      const changedRepos = named.size > 1 ? named : new Set(reposPlanReaches((extras.steps ?? plan.slices) as PlanStepFiles[], slugs, ownSlug));
      if (changedRepos.size < 2 || homeOf()) return null;
      const plannedLoc = (extras.steps ?? plan.slices).reduce((sum, st) => sum + (Number.isFinite(st.est_loc) ? st.est_loc : 0), 0);
      const { size, flags } = sizeAssessment({ decision: sizeDecision, planned: plannedLoc, limits: sizeLimit });
      return splitExit(size, flags, splitStepsOf(), candidates);
    };
    /** The facts by script, then the two things a script cannot judge, asked of the record, the scenarios, the map, the risk and the steps: never the plan's own brief, assumptions or rollback. */
    const checkPlan = async (current: NonNullable<typeof plan>) => {
      const planDoc = planOf({ brief: current.brief, criteria: current.criteria, assumptions: current.assumptions, slices: extras.steps ?? current.slices, rollback: current.rollback, outOfScope: extras.outOfScope, version: planRuns, ...(extras.migration !== undefined ? { migration: extras.migration } : {}), ...(extras.flags !== undefined ? { flags: extras.flags } : {}) });
      const facts = planFacts(planDoc, cases, map);
      const judgedCheck = await judge("plan_check", { record: task.record ?? null, brief: "", criteria: current.criteria, assumptions: [], slices: current.slices, migration: extras.migration ?? "", flags: extras.flags ?? [], cases, ...mapPart(), ...reposPart(), ...riskPart });
      const problems = [...facts.issues, ...judgedCheck.problems];
      planCheck = { ...judgedCheck, problems, verdict: judgedCheck.verdict === "proceed" && facts.issues.length > 0 ? "flag" : judgedCheck.verdict };
      planIssues = facts.issues;
      planNotes = facts.notes;
      finalPlan = planDoc;
    };

    // A re-plan a person sent back at its gate is revised, not written again: the planner reads its own plan and what the person said of it.
    const backed = lastGate?.decision === "sent_back" && lastGate.requested.outcome === undefined && Array.isArray(lastGate.requested.slices) && lastGate.requested.slices.length > 0 ? lastGate.requested : null;
    const sentBackPlan = backed
      ? { brief: typeof backed.brief === "string" ? backed.brief : "", criteria: strings(backed.criteria), assumptions: strings(backed.assumptions), slices: backed.slices as PlanContext["slices"] }
      : null;
    const sentBackWhy = `person: ${lastGate?.reason ? flatNote(lastGate.reason) : "(no note)"}`;
    let designedFor: { cases: TestCase[]; criteria: ReturnType<typeof criteriaOf>; gone: Set<string> } | null = null;
    /** Criteria with no scenario now that an approved plan of the card had one for: the gate says they were lost, not that they cannot be tested. */
    let lost: string[] = [];
    planning: for (;;) {
      // The planner: the first run, or a re-run with what plan_check found.
      planRuns += 1;
      planRunsOnLane += 1;
      const planned = await deps.runPack(lane === "fast" ? "plan_fast" : "plan", sub(planRuns === 1 ? "plan" : `plan-${planRuns}`), {
        ...(plan
          ? { plan: { record: task.record ?? null, ...plan, cases, round: planRuns, ...(review ? { review } : {}), ...mapPart(), ...reposPart(), ...riskPart, ...replanPart, ...specPart } }
          : sentBackPlan
            ? { plan: { record: task.record ?? null, ...sentBackPlan, round: planRuns, review: [sentBackWhy], ...mapPart(), ...reposPart(), ...riskPart, ...replanPart, ...specPart } }
            : { plan: { record: task.record ?? null, brief: "", criteria: task.criteria, assumptions: [], slices: [], ...(review ? { review } : {}), ...mapPart(), ...reposPart(), ...riskPart, ...replanPart, ...specPart } }),
      });
      if (planned.outcome !== "pass") {
        const note = repoQuestion("the planner", planned);
        if (!note) return ended(planned);
        review = [note];
        continue;
      }
      results.push(planned);
      const d = planned.detail ?? {};
      if (lane === "fast" && d.needsFullPlan === true) {
        await goFull(`the fast planner asked for the full plan: ${String(d.summary ?? "the ticket is bigger than it looked")}`);
        // The full planner reads why the fast planner refused (FP-015).
        review = [`fast planner: ${flatNote(String(d.summary ?? "the ticket is bigger than it looked"))}`];
        continue;
      }
      plan = adopt(d);
      // A plan entirely for one other repository of the board moves the card there now: scenarios designed here would test the wrong code.
      const early = homeOf();
      if (early) return { outcome: "pass", ...combine(results), detail: { summary: plan.summary ?? plan.brief, home: early, rehome: true } };
      const cut = repoSplit();
      if (cut) return cut;

      // The fast lane's owners are asked about again from the plan's own files, never the ticket's words: more than one owning team leaves the lane.
      if (lane === "fast" && deps.graph) {
        const paths = [...new Set((extras.steps ? extras.steps.flatMap((st) => st.files ?? st.touchpoints) : plan.slices.flatMap((sl) => sl.touchpoints)))];
        const config = (await deps.policies.for(task.repoPath)).factory?.fast_lane ?? FACTORY_DEFAULTS.fast_lane;
        let verdict: { cross: number } | { why: string } | null = null;
        if (!deps.graph.owners) verdict = { why: "the owners could not be checked" };
        else {
          const found = await deps.graph.owners(task.repoPath!, paths).catch((): "failed" => "failed");
          if (found === "failed") verdict = { why: "the code graph could not be asked" };
          else if (found === null) verdict = { why: "no code graph" };
          else if (paths.length === 0) verdict = { why: "the fast plan names no file" };
          else if (found.dropped && found.dropped > 0) verdict = { why: `${found.dropped} paths could not be looked up in CODEOWNERS` };
          else if (!found.codeowners) verdict = { why: "the repository has no CODEOWNERS" };
          else {
            const teams = new Set(found.owners.flatMap((o) => o.owners)).size;
            if (teams > 1 && !config.cross_team) verdict = { cross: teams };
          }
        }
        ownersRechecked = true;
        if (verdict && "cross" in verdict) {
          await goFull(`the fast plan's own files reach ${verdict.cross} owning teams; planned in full`);
          continue;
        }
        ownersFlag = verdict?.why;
      }

      // The test designer, told the criteria it missed until none is left or the rounds run out.
      let roundsOnThisPlan = 0;
      gaps = [];
      notes = [];
      cases = [];
      coverage = { verdict: "skipped", problems: [], answer: null };
      const criteria = criteriaOf(plan.criteria);
      const textOf = (ids: string[]) => ids.map((id) => criteria.find((c) => c.id === id)?.text ?? id);
      // A re-plan starts from the approved scenarios: each one the reason does not touch is kept word for word, so it keeps its id and its
      // written test (an id carries over only on the same when and then; DISC-53's replan reworded every scenario and lost every test).
      // Each criterion starts from the newest approved plan that had a scenario for it (a later, shorter plan erases nothing), and a planner's
      // re-run keeps what was designed for the plan before it: the designer answers with what it adds or changes (`foldRound`).
      const approvedBefore = context.replan ? approvedBaseline(context.approvals, criteria) : [];
      const designedBefore = context.replan && designedFor ? carryScenarios(designedFor.cases, designedFor.criteria, criteria).kept : [];
      cases = designedBefore.length > 0 ? foldRound(approvedBefore.filter((s) => !designedFor!.gone.has(s.id ?? "")), { answered: designedBefore }).cases : approvedBefore;
      const gone: Set<string> = designedFor?.gone ?? new Set<string>();
      /** The thin criteria the designer was last told about, and those it answered nothing for (the words matched, the criterion has no limit). */
      const thinTold = new Set<string>();
      const thinSettled = new Set<string>();
      for (;;) {
        roundsOnThisPlan += 1;
        testRuns += 1;
        const designed = await deps.runPack(lane === "fast" ? "test_design_fast" : "test_design", sub(`tests-${testRuns}`), {
          // The designer reads the criteria and the goal only: no steps, brief, assumptions, map or risk.
          plan: { ...(isDocsOnly(plan.slices.flatMap((s) => s.touchpoints ?? [])) ? { docsOnly: true } : {}), ...((await noBrowser()) ? { browser: "none" as const } : {}), record: task.record ?? null, brief: "", criteria: plan.criteria, assumptions: [], slices: [], ...(cases.length ? { cases } : {}), ...(notes.length ? { coverage_notes: notes } : {}), ...(approvedBefore.length && context.replan ? { replan: context.replan } : {}), round: roundsOnThisPlan, ...framesPart, ...reposPart() },
        });
        if (designed.outcome !== "pass") {
          const note = repoQuestion("the test designer", designed);
          if (!note) return ended(designed);
          review = [note];
          continue planning;
        }
        results.push(designed);
        const answered = ((designed.detail?.cases as TestCase[] | undefined) ?? []).filter((c) => c && typeof c === "object");
        const drops = (Array.isArray(designed.detail?.drops) ? (designed.detail.drops as Array<{ id?: unknown; reason?: unknown }>) : []).flatMap((d) => (typeof d?.id === "string" && typeof d.reason === "string" ? [{ id: d.id, reason: d.reason }] : []));
        const replaces = Array.isArray(designed.detail?.replaces) ? (designed.detail.replaces as (string | null)[]) : [];
        const folded = foldRound(cases, { answered, replaces, drops });
        cases = folded.cases;
        for (const d of folded.dropped) {
          gone.add(d.id);
          flagged.add(`coverage: scenario ${d.id} dropped: ${flatNote(d.reason)}`);
        }
        for (const id of replaces) if (id) gone.add(id);
        // A scenario may cite a frame by id; one the spec does not name is dropped, and a person sees that at the gate.
        cases = cases.map((c) => {
          const cited = (c as { frame_ref?: string | null }).frame_ref;
          if (!cited || designSpec?.frames.some((f) => f.id === cited)) return c;
          flagged.add(`design.frame_ref: ${(c as { id?: string }).id ?? c.title} cites ${cited}, which the spec does not name`);
          const { frame_ref: _dropped, ...kept } = c as TestCase & { frame_ref?: string | null };
          return kept as TestCase;
        });
        report = coverageOf(criteria, cases);
        gaps = textOf(report.gaps);
        notes = [];
        // The fast lane asks nothing of coverage_check and designs once: a criterion left unnamed is flagged below.
        if (lane === "fast") break;
        // coverage_check reads ids only: the criteria with their ids and the scenarios, no steps, brief, map, risk or record.
        coverage = await judge("coverage_check", { record: null, brief: "", criteria: plan.criteria, assumptions: [], slices: [], cases });
        // A typed decision cannot name a criterion: a confident "untestable" leaves the criteria with no scenario out of the score and the loop.
        const untestable = coverage.answer && flag(coverage.answer, "untestable") === true && coverage.verdicts?.untestable === "proceed" ? report.gaps : [];
        report = coverageOf(criteria, cases, { untestable });
        const open = report.gaps.filter((id) => !untestable.includes(id));
        gaps = textOf(open);
        const notPinned = coverage.answer && flag(coverage.answer, "pins") === false && coverage.verdicts?.pins === "proceed";
        // The word list guesses. A criterion the designer was told about, and answered nothing new for, has no limit or error: it is not asked again.
        const answeredFor = new Set(answered.map((c) => (c as { criterion_ref?: string | null }).criterion_ref).filter((ref): ref is string => typeof ref === "string"));
        for (const id of thinTold) if (!answeredFor.has(id)) thinSettled.add(id);
        const thinOpen = report.thin.filter((id) => !thinSettled.has(id));
        thinTold.clear();
        for (const id of thinOpen) thinTold.add(id);
        notes = [
          ...open.map((id) => `${id} has no scenario: ${textOf([id])[0]}`),
          // Facts only: what to do with each is the prompt's (RM-001), since this list is a data block.
          ...thinOpen.map((id) => `${id}: no \`edge\` or \`failure\` scenario; its text has "${limitOrErrorWord(textOf([id])[0]!) ?? "?"}", a word that often marks a limit or an error. Criterion: ${textOf([id])[0]}`),
          ...(notPinned ? ["At least one scenario does not pin its criterion. The coverage check did not say which."] : []),
        ];
        if ((notes.length === 0 && report.score >= coverageBar) || roundsOnThisPlan >= coverageRounds) break;
      }
      designedFor = { cases, criteria, gone };
      lost = lostCriteria(context.approvals, criteria, report.gaps);
      for (const f of [...flagged]) if (f.startsWith("coverage: lost")) flagged.delete(f);
      if (lost.length > 0) flagged.add(`coverage: lost: ${lost.join(", ")} had scenarios in an approved plan and have none here: send the plan back rather than excuse them`);
      const underBar = report.score < coverageBar;
      if (lane === "fast" && report.gaps.length > 0) flagged.add("coverage");
      // What the decision excused as untestable is a person's to see: the verdict is at least `flag` and the gate names each excused criterion.
      const excused = report.untestable.map((id) => `${id} (${textOf([id])[0]})`);
      if ((gaps.length > 0 || notes.length > 0 || underBar || excused.length > 0) && coverage.verdict === "proceed") coverage = { ...coverage, verdict: "flag" };
      if (excused.length > 0) flagged.add(`coverage: excused as untestable, not covered: ${excused.join(", ")}`);

      // The plan against the record: a finding sends the planner back, within the cap.
      await checkPlan(plan);
      if (lane === "fast") {
        // One plan check, no re-run: unsure whether the plan fits means the ticket needs the full path.
        if (planCheck.verdict !== "ask") break;
        await goFull(`${doubtsOf(planCheck).join("; ")}; planned again in full`);
        continue;
      }
      const wrong = planCheck.problems.length > 0 || planCheck.verdict === "ask";
      if (!wrong || planRunsOnLane > planCheckRetries) break;
      review = planCheck.problems.length ? planCheck.problems : doubtsOf(planCheck);
    }

    // The council reads a plan that passed plan_check: a security reviewer and an independent second opinion, on a high-risk or large card.
    // A step on the control plane makes the card high risk below, so it counts here too. A council never fails the stage.
    const councilCfg: CouncilConfig = { ...FACTORY_DEFAULTS.plan.council, ...repoPlan?.council };
    const councilFiles = (finalPlan?.steps ?? []).flatMap((s) => s.files ?? s.touchpoints);
    let council: { passed: boolean; rounds: number; transcript: CouncilTurn[] } | undefined;
    // A plan the check still refuses, or cannot judge, is flagged for a person already: the council has nothing to add.
    const checked = planCheck.problems.length === 0 && planCheck.verdict !== "ask";
    if (plan && checked && councilDue(controlPlaneFiles(councilFiles).length > 0 ? "high" : level, task.classification?.sizeBucket ?? task.record?.size, councilCfg, lane === "fast")) {
      const transcript: CouncilTurn[] = [];
      /** One member's turn: its answer, or a turn that says it did not answer. */
      const turn = async (who: Member, round: 1 | 2, current: NonNullable<typeof plan>): Promise<CouncilTurn> => {
        const text = councilPlanText(current, extras);
        const result = await deps
          .runPack(`council_${who}`, sub(`council-${who}-${round}`), { plan: { record: task.record ?? null, brief: "", criteria: current.criteria, assumptions: [], slices: [], council: { plan: text, criteria: current.criteria, round, transcript: [...transcript] } } })
          .catch((error: unknown): StageResult => ({ outcome: "fail", detail: { error: error instanceof Error ? error.message : String(error) } }));
        results.push(result);
        if (result.outcome !== "pass") return { member: who, round, summary: `did not answer: ${String(result.detail?.error ?? result.detail?.reason ?? result.outcome).slice(0, 200)}`, findings: [] };
        const found = Finding.array().safeParse(result.detail?.findings);
        // Findings that do not parse are no answer: they are not "nothing to add".
        if (!found.success) return { member: who, round, summary: "did not answer: its findings were not valid", findings: [] };
        return { member: who, round, summary: String(result.detail?.summary ?? "").slice(0, 300), findings: found.data };
      };
      let asked: Member[] = [...MEMBERS];
      let open = new Map<Member, Finding[]>();
      let roundsRun = 0;
      let revisionFailed = false;
      for (let round = 1 as 1 | 2; round <= councilCfg.rounds; round = 2) {
        const current = plan;
        const earlier = open;
        open = new Map();
        for (const who of asked) {
          const answered = await turn(who, round, current);
          transcript.push(answered);
          // A member that did not answer has not settled what it found before: those findings stay open.
          const kept = answered.summary.startsWith("did not answer") ? earlier.get(who) : undefined;
          if (answered.findings.length > 0) open.set(who, answered.findings);
          else if (kept) open.set(who, kept);
        }
        roundsRun = round;
        if (open.size === 0 || round === councilCfg.rounds) break;
        // Findings, and another round to follow: the planner revises with them as its review, and plan_check reads the revision once.
        planRuns += 1;
        review = [...open.entries()].flatMap(([who, list]) => list.map((f) => `council ${who}${findingPlace(f) ? `, ${findingPlace(f)}` : ""}: ${f.title}: ${f.body}`));
        const revised = await deps.runPack("plan", sub(`plan-${planRuns}`), { plan: { record: task.record ?? null, ...plan, cases, round: planRuns, review, ...mapPart(), ...reposPart(), ...riskPart, ...replanPart, ...specPart } });
        results.push(revised);
        // A question or a usage limit from the revision is the stage's own result: the planner is not done, so the council cannot be.
        if (revised.outcome === "needs_input" || revised.rateLimited) return ended(revised);
        if (revised.outcome !== "pass") {
          // The old plan stands; the findings stay open and the council has not passed.
          const why = String(revised.detail?.error ?? revised.detail?.reason ?? revised.outcome).slice(0, 200);
          transcript.push({ member: [...open.keys()][0]!, round: 2, summary: `the planner could not revise: ${why}`, findings: [] });
          revisionFailed = true;
          break;
        }
        plan = adopt(revised.detail ?? {}, plan.criteria);
        await checkPlan(plan);
        // The plan changed since round 1: every member reads the revised plan, not only those that found something.
        asked = [...MEMBERS];
      }
      for (const who of open.keys()) flagged.add(`council.${who}`);
      // Passed: no open findings and every member's last turn answered.
      const lastTurns = MEMBERS.map((who) => transcript.filter((t) => t.member === who && !t.summary.startsWith("the planner could not revise")).at(-1));
      const everyoneAnswered = lastTurns.every((t) => t !== undefined && !t.summary.startsWith("did not answer") && t.findings.length === 0);
      council = { passed: open.size === 0 && !revisionFailed && everyoneAnswered, rounds: roundsRun, transcript };
    }

    // The risk was fixed before the plan, so the files the planner named could not raise it: a script reads them now. A step that touches the
    // control plane (CI, ownership, luna.yaml, a lockfile) makes the plan high risk, whatever its ticket reads like; the raised level is what the
    // approvers rule and Ship read, and the machine's own floor from here on.
    const stepFiles = (finalPlan?.steps ?? []).flatMap((s) => s.files ?? s.touchpoints);
    const control = controlPlaneFiles(stepFiles);
    let riskRaised: string | undefined = floorRaised;
    if (control.length > 0 && level !== "high") {
      level = "high";
      risk = { ...risk, level: "high", machine: "high" };
      riskRaised = `a step touches a control-plane file: ${control.slice(0, 5).join(", ")}`;
    }
    // Step files outside the map's change and test files (a file it marks read, or does not name) and not declared new are flagged.
    if (map) {
      const allowed = new Set(map.files.filter((f) => f.role !== "read").map((f) => f.path.replace(/^(\.\/)+/, "")));
      const created = new Set((finalPlan?.steps ?? []).flatMap((s) => s.new_files ?? []).map((f) => f.replace(/^(\.\/)+/, "")));
      if (stepFiles.some((f) => !allowed.has(f.replace(/^(\.\/)+/, "")) && !created.has(f.replace(/^(\.\/)+/, "")))) flagged.add("plan outside map");
    }

    // Who may approve a high-risk plan reads CODEOWNERS and nothing a model wrote (the mapper's `owners` is display only).
    let ruleOwners: OwnersState = { state: "skipped" };
    if (level === "high" && task.repoPath) {
      const found = deps.graph?.owners ? await deps.graph.owners(task.repoPath, ruleFiles(map, stepFiles)).catch((): "failed" => "failed") : null;
      ruleOwners = ownersStateOf(found);
      if (ruleOwners.state === "not_checked") flagged.add(`outside approver not checked: ${ruleOwners.reason}`);
    }
    // The script that rules: the plan's own step estimates (else the slices'), against the repository's limits.
    const plannedLoc = (extras.steps ?? plan!.slices).reduce((sum, st) => sum + (Number.isFinite(st.est_loc) ? st.est_loc : 0), 0);
    const { size, flags: sizeFlags } = sizeAssessment({ decision: sizeDecision, planned: plannedLoc, limits: sizeLimit });
    for (const f of sizeFlags) flagged.add(f);
    const planSteps = splitStepsOf();
    // A plan entirely for one other repository of the board moves the card there (GATHERAPP-6) instead of being split into one part.
    const home = homeOf();
    // A re-plan in the rounds above can reach a second repository: it is cut per repository here too.
    const repoCut = repoSplit();
    if (repoCut) return repoCut;
    if (deps.split && !keptWhole && size.verdict === "over") return splitExit(size, sizeFlags, planSteps);
    if (keptWhole && size.verdict === "over") flagged.add("over the size limit: kept whole by a person");
    const verdicts = { coverage: coverage.verdict, plan: planCheck.verdict, risk: riskJudged.verdict };
    for (const [name, verdict] of Object.entries(verdicts)) if (verdict === "flag" || verdict === "ask") flagged.add(name);
    if (map?.stale) flagged.add("map stale");
    if (context.replan && !changed?.trim()) flagged.add("replan: the planner did not say what it changed");
    // A fast lane whose owners could not be looked at says so at the gate: the plan's own files were asked about when the graph can; else triage's note stays.
    if (lane === "fast" && ownersFlag) flagged.add(`owners not checked: ${ownersFlag}`);
    else if (lane === "fast" && task.record?.decision === "fast_lane" && task.record.ownersNotChecked && ownersFlag === undefined && !ownersRechecked) flagged.add(`owners not checked: ${task.record.ownersNotChecked}`);
    // The triage signals the person did not settle and the machine let through: shown at this gate as `triage.<field>`.
    if (task.classification) {
      const repo = await deps.policies.for(task.repoPath);
      const triage = triageVerdicts(task.classification, repo.factory?.triage ?? FACTORY_DEFAULTS.triage, { ...(repo.decisions.triage_signals ? { overrides: repo.decisions.triage_signals } : {}) });
      for (const v of Object.values(triage)) if (v.verdict !== "proceed") flagged.add(`triage.${v.field}`);
    }

    // Answers the question council settled stand in the record: a person sees them at this gate, and the clock never approves past them.
    const settledByCouncil = (task.record?.qa ?? []).filter((q) => q.by === "council" && q.answer !== null).map((q) => ({ question: q.question, answer: q.answer, evidence: q.evidence ?? [] }));
    if (settledByCouncil.length > 0) flagged.add("triage.council");

    return {
      outcome: "pass",
      ...combine(results),
      detail: {
        ...(settledByCouncil.length > 0 ? { settledByCouncil } : {}),
        summary: plan!.summary ?? plan!.brief,
        brief: plan!.brief,
        criteria: plan!.criteria,
        assumptions: plan!.assumptions,
        slices: plan!.slices,
        ...(plan!.rollback !== undefined ? { rollback: plan!.rollback } : {}),
        // The v2.2 Plan, beside the keys an open gate from before this wave carries. Its version is the planner's run count.
        plan: finalPlan!,
        // The one other repository of the board the plan is entirely for: the pipeline moves the card there.
        ...(home ? { home } : {}),
        // What the plan check's script found wrong with the plan, still open when the planner's re-runs ran out.
        planIssues,
        ...(planNotes.length ? { planNotes } : {}),
        // The plan's groups (RFC 0014): the steps that can be built apart. Shown at the gate; approval does not change.
        groups: groupsView(groupsOf(plan!.slices)),
        ...(riskRaised ? { riskRaised } : {}),
        ...(context.replan ? { replan: context.replan, ...(changed?.trim() ? { changed } : {}) } : {}),
        cases,
        // Coverage by criterion id: what each criterion's scenarios are, the score against the repo's bar, and what is still open.
        coverageReport: { score: report.score, bar: coverageBar, gaps: report.gaps, thin: report.thin, untestable: report.untestable, open: notes, ...(lost.length ? { lost } : {}), per: report.per.map((p) => ({ id: p.criterion.id, text: p.criterion.text, scenarios: p.scenarios, types: p.types })) },
        risk,
        // Who may approve, from the repo's `plan.approvers` (the diagram's numbers when it says nothing) and the code map's owners, in the gate's words.
        approvalRule: approvalRule(level, repoPlan?.approvers ?? FACTORY_DEFAULTS.plan.approvers, ruleOwners),
        ...(level === "high" ? { ruleOwners } : {}),
        verdicts,
        size,
        // The decisions' records, so the gate's outcome can be written onto them (decision-truth.ts).
        decisions: Object.fromEntries(([["coverage_check", coverage], ["plan_check", planCheck], ["risk_score", riskJudged]] as const).flatMap(([pack, judged]) => (judged.recordId ? [[pack, judged.recordId]] : [])).concat(sizeRecordId ? [["size_estimate", sizeRecordId]] : [])),
        ...(designPart ? { design: designPart } : {}),
        rounds: { tests: testRuns, plan: planRuns, ...(council ? { council: council.rounds } : {}) },
        ...(council ? { council } : {}),
        flagged: [...flagged],
        map,
        ...(mapNote ? { mapNote } : {}),
        lane,
        ...(laneNote ? { laneNote } : {}),
      },
    };
  };
}

/** The words of a pack's questions: the summary, each question and its recommended answer. */
function questionText(detail: Record<string, unknown> | undefined): string {
  const answer = (detail?.answer && typeof detail.answer === "object" ? detail.answer : detail ?? {}) as { summary?: unknown; questions?: unknown };
  const asked = Array.isArray(answer.questions) ? (answer.questions as Array<Record<string, unknown>>) : [];
  return [answer.summary, ...asked.flatMap((q) => [q?.question, q?.text, q?.recommended])].filter((t): t is string => typeof t === "string" && t.length > 0).join(" ");
}
