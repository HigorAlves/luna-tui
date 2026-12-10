// When a stopped card may be answered by the machine, and what its gate says about itself. Pure: no clock, no database.
//
// Every stop has a kind, and one table says for each kind what the machine suggests, whose fault such a stop usually is and whether the machine
// may answer it at all. An approve resumes a card with fresh retry counters, and some approves grant more than a retry: a raised ceiling, a
// plan, a go-ahead past the scope guard, a merge. Those stay with people. The machine answers only a stop where running the stage again, with an
// instruction, grants nothing: an environment that hiccuped, a merge conflict, a flaky test, files outside the plan, a stage that simply failed.
import type { GateAuto, GateFault, GatePayload, TaskRoute, TaskState } from "@hardness/contracts";

import { LOOP_STUCK } from "@hardness/contracts";

import { NO_PROGRESS, NO_PROGRESS_SUGGESTION } from "@domain/build/build-progress.ts";
import { transientCause } from "./transient.ts";

export type StopKind =
  | "env_broken"
  | "merge_conflict"
  | "flaky_tests"
  | "undeclared_scope"
  | "other"
  | "stage_failed"
  | "crash"
  | "loop_guard"
  | "no_progress"
  | "too_complex"
  | "plan_wrong"
  | "head_moved"
  | "design_budget"
  | "guard_blocked"
  | "budget"
  | "run_cap"
  | "loop_cap"
  | "aborted"
  | "stopped"
  | "ship"
  | "ship_unsure"
  | "pr_route";

export interface Stop {
  /** What the machine does when it answers: apply the suggestion, or just run the stage again. Null: only a person answers this kind. */
  auto: "suggestion" | "retry" | null;
  /** The instruction the next run gets (a note on the resume, as a person's would be); empty where only a person answers. */
  suggest: string;
  /** Whose problem such a stop usually is, when the stop does not say. */
  fault: GateFault;
  /** Why the machine leaves it to a person, in a few words (the gate's `autoOff`). */
  person?: string;
}

/** The one table. Adding a kind here is the only way a stop becomes machine-answerable. */
export const STOPS: Record<StopKind, Stop> = {
  env_broken: { auto: "retry", suggest: "The last run stopped on the environment. Do the same work again.", fault: "environment" },
  // Only the ui-designer helper raises this stop (its commits conflict with the implementer's): a person merges them, so the machine does not answer it.
  merge_conflict: { auto: null, suggest: "", fault: "change", person: "the ui-designer's commits conflict with the implementer's: a person merges them" },
  flaky_tests: { auto: "suggestion", suggest: "Run the failing tests again. If they pass with no change, continue the work. If a test fails for a reason of its own (a clock, the network), follow your prompt's rule for a wrong test.", fault: "base" },
  undeclared_scope: { auto: "suggestion", suggest: "Declare in outOfMap each file outside the plan that the change needs, with its reason. Revert the other files that this run changed. Do not revert changes that were on the branch before this run.", fault: "change" },
  other: { auto: "retry", suggest: "Run the stage again. Change what the stop reason names.", fault: "unknown" },
  stage_failed: { auto: "retry", suggest: "run the stage again", fault: "unknown" },
  crash: { auto: "retry", suggest: "run the stage again", fault: "harness" },
  loop_guard: { auto: "suggestion", suggest: NO_PROGRESS_SUGGESTION, fault: "unknown" },
  no_progress: { auto: "suggestion", suggest: NO_PROGRESS_SUGGESTION, fault: "unknown" },
  too_complex: { auto: null, suggest: "", fault: "change", person: "too big for the engine: a person splits the card or raises the limits" },
  plan_wrong: { auto: null, suggest: "", fault: "change", person: "a plan found wrong: only a person approves a plan" },
  head_moved: { auto: null, suggest: "", fault: "change", person: "the branch moved after the evidence was made: a person looks first" },
  design_budget: { auto: null, suggest: "", fault: "change", person: "a spent design budget: only a person grants more" },
  // The stage guard blocked a tool call on a ticket from outside the team: only a person reads the guard events and decides.
  guard_blocked: { auto: null, suggest: "", fault: "change", person: "the stage guard blocked a tool call on an untrusted ticket: a person reads the guard events first" },
  budget: { auto: null, suggest: "", fault: "unknown", person: "a spent budget: only a person raises a ceiling" },
  run_cap: { auto: null, suggest: "", fault: "change", person: "the card used all its Build runs: more runs are a person's call" },
  loop_cap: { auto: null, suggest: "", fault: "change", person: "the same loop failed several times: a person looks at why" },
  aborted: { auto: null, suggest: "", fault: "unknown", person: "it was stopped or aborted: a person decides whether to go on" },
  stopped: { auto: null, suggest: "", fault: "unknown", person: "stopped by a person: they decide when to go on" },
  ship: { auto: null, suggest: "", fault: "unknown", person: "a stop in Ship: the merge is a person's" },
  // The one Ship stop the machine answers: the watch could not decide how to read a reviewer's comment and its first option says what it would do. An approve makes it
  // do that (a fix with its checks, an answer to a question), and it grants nothing: no merge, no approval, no plan. The merge and readiness stops stay `ship`.
  ship_unsure: { auto: "suggestion", suggest: "go on as the machine read the comment", fault: "change" },
  pr_route: { auto: null, suggest: "", fault: "unknown", person: "a stop on a pull request task: it acts on someone else's PR" },
};

/** What a stop is known by: the typed escalation, its words, where the card resumes and what the stage put in the gate's payload. */
export interface StopFacts {
  escalation?: string | undefined;
  reason: string;
  resumeTo: TaskState | null;
  route: TaskRoute;
  /** The gate's `requested` payload as the stage and the pipeline made it. */
  requested: Record<string, unknown>;
  /** The card's text came from a stranger (`trustOf`), or from the Luna Notch: a person answers every stop of it. */
  untrusted?: boolean;
}

const str = (value: unknown): string => (typeof value === "string" ? value : "");

/** A spent budget is the typed kind `budget` (what a stop opened now carries), else Build's own flag (`budget.spent`, or the tests step's `budgetSpent`) or the pipeline's "budget: ..." line: the fallback for rows older than the kind. */
function budgetSpent(facts: StopFacts): boolean {
  const budget = facts.requested.budget as { spent?: unknown } | undefined;
  const decided = (facts.requested.escalationDecision as { reason?: unknown } | undefined)?.reason;
  return facts.escalation === "budget" || decided === "budget" || facts.requested.budgetSpent === true || (typeof budget?.spent === "string" && budget.spent !== "") || /^budget:/i.test(facts.reason);
}

export function stopKindOf(facts: StopFacts): StopKind {
  if (facts.route !== "feature" && facts.route !== "setup") return "pr_route";
  // Build's spent budget has been labelled `too_complex`: the number says what it is, whatever the label.
  if (budgetSpent(facts)) return "budget";
  // Only the watch's own flag, and only where it resumes: the merge and every readiness stop are a person's.
  if (facts.resumeTo === "awaiting_ship" && facts.requested.unsureDecision === true) return "ship_unsure";
  // The watch could not read an item (a call failed for a moment, a pack did not run) and left it unread: running the watch again grants nothing.
  // What waiting does not fix (a sandbox image that is gone: step `runtime`) is still left to a person by `personReason`.
  if (facts.resumeTo === "awaiting_ship" && facts.requested.watchRetry === true && facts.escalation === "env_broken") return "env_broken";
  if (facts.resumeTo === "shipping" || facts.resumeTo === "awaiting_ship") return "ship";
  // The guard ended a run that repeated one failure. That says what the run did, not that the card is too big for its engine.
  if (facts.reason.trim().startsWith(LOOP_STUCK)) return "loop_guard";
  // The watch ended a run that went the limit's minutes without improving anything (RFC 0014): what the run did, not that the card is too big.
  if (facts.reason.trim().startsWith(NO_PROGRESS)) return "no_progress";
  // `other` is what Build's decision calls a stop it has no type for, the machine's own caps included: their sentence says what they are.
  if (facts.escalation && facts.escalation !== "other" && facts.escalation in STOPS) return facts.escalation as StopKind;
  const reason = facts.reason.trim();
  if (/^aborted$/i.test(reason)) return "aborted";
  if (/^stopped$/i.test(reason)) return "stopped";
  if (/^stage loop crashed/i.test(reason)) return "crash";
  if (/^implementer used all \d+ runs/i.test(reason)) return "run_cap";
  if (/failed \d+ times|same findings came back|^stuck:|could not answer \d+ times/i.test(reason)) return "loop_cap";
  if (/ failed$/i.test(reason)) return "stage_failed";
  return "other";
}

/** The environment steps that a person or the repo changes: waiting does not fix them. */
const ENV_PERSON_STEPS: ReadonlySet<string> = new Set(["secrets", "seccomp", "runtime", "network", "checks"]);

/** Why a stop of an answerable kind is still a person's, or null when the machine may answer it. */
function personReason(facts: StopFacts, kind: StopKind): string | null {
  const stop = STOPS[kind];
  if (stop.auto === null) return stop.person ?? "only a person answers this";
  // A stop the machine itself caused (its own wait that ran out, a revert it could not make) is retried once whatever step it names: no person's change helps it.
  if (kind === "env_broken" && facts.requested.fault !== "harness") {
    const step = str(facts.requested.step);
    if (ENV_PERSON_STEPS.has(step)) return "the environment needs a change waiting does not make (a credential, the runtime, the policy)";
    if (step === "install" && transientCause({ ...facts.requested, escalation: "env_broken", reason: `${facts.reason}\n${str(facts.requested.reason)}` }) === null) {
      return "the install failed for a reason waiting does not fix (lockfile, image, disk, a blocked host)";
    }
  }
  if (kind === "undeclared_scope" && /switched off|turned off|disabled a (?:check|test)/i.test(facts.reason)) return "a check was switched off: only a person decides that";
  return null;
}

/** Numbers, hashes, timestamps and temporary run ids change from one occurrence of a stop to the next; the rest is what the stop is. */
function normalise(text: string): string {
  return text
    .toLowerCase()
    .replace(/\d{4}-\d\d-\d\d[t ]?[\d:.]*z?/g, "")
    .replace(/\b[0-9a-f]{7,40}\b/g, "#")
    .replace(/\d+/g, "#")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 160);
}

/** Git and package managers redraw progress with `\r`; ANSI colours are no sentence either. */
const PROGRESS = /^\s*(?:[A-Za-z][A-Za-z ]*:\s+\d+%.*|[A-Za-z]+ \(\d+\/\d+\)\.*)\s*$/;
// eslint-disable-next-line no-control-regex
const ANSI = /\u001b\[[0-9;]*[A-Za-z]/g;
const REASON_MAX = 400;

/** A reason for a person: no progress lines, no colours, one paragraph, a few hundred characters. */
export function cleanReason(raw: string): string {
  const lines = raw
    .replace(ANSI, "")
    .split(/[\r\n]+/)
    .filter((line) => line.trim() !== "" && !PROGRESS.test(line));
  const text = lines.join(" ").replace(/\s+/g, " ").trim();
  return text.length > REASON_MAX ? `${text.slice(0, REASON_MAX - 3).trimEnd()}...` : text;
}

/** The stop's signature: kind, step and reason, with the volatile parts normalised. Two gates with the same one are the same stop coming back. */
export function stopSignature(facts: StopFacts): string {
  const step = str(facts.requested.step) || facts.resumeTo || "";
  return `${stopKindOf(facts)}|${step}|${normalise(cleanReason(facts.reason))}`;
}

export interface AutoPlanInput {
  facts: StopFacts;
  /** When the gate opened (or when a person last took a hold off it): the wait counts from here. */
  openedAt: Date;
  config: { afterMinutes: number; max: number; cardMax: number };
  /** Automatic answers this stop (same signature) already had on this card. */
  sameStop: number;
  /** Automatic answers this card already had in all. */
  onCard: number;
  held: boolean;
  /** The suggestions the machine already answered this same stop with: none is given again. */
  used?: readonly string[];
}

const times = (n: number): string => (n === 1 ? "once" : n === 2 ? "twice" : `${n} times`);

/** Whether the machine will answer this gate by itself, and when; else why it waits for a person. */
export function autoPlan(input: AutoPlanInput): { auto: GateAuto } | { autoOff: string } {
  const { facts, config } = input;
  if (config.afterMinutes <= 0) return { autoOff: "automatic answers are off (gates.escalated.auto_after_minutes: 0)" };
  if (config.max <= 0) return { autoOff: "automatic answers are off (gates.escalated.auto_max: 0)" };
  const kind = stopKindOf(facts);
  if (facts.untrusted === true) return { autoOff: "a card from an untrusted source: only a person answers its stops" };
  const person = personReason(facts, kind);
  if (person) return { autoOff: person };
  if (input.onCard >= config.cardMax) return { autoOff: `answered ${config.cardMax} times by itself on this card, the most it may` };
  if (input.sameStop >= config.max) return { autoOff: `answered ${times(config.max)} by itself, the same stop came back` };
  // A stop the machine itself caused (a revert it could not make, a wait of its own that ran out) is retried at once, once; back again, a person looks.
  const harness = facts.requested.fault === "harness";
  if (harness && input.sameStop >= 1) return { autoOff: "a stop the machine itself caused came back after a retry: a person looks at why" };
  const suggestion = pickSuggestion(facts, input.used ?? []);
  if (suggestion === null) return { autoOff: "every suggestion repeats what already failed on this card: a person decides what to do instead" };
  const own = Array.isArray(facts.requested.options) && facts.requested.options.some((o) => typeof o === "string" && o.trim() !== "");
  return {
    auto: {
      at: new Date(input.openedAt.getTime() + (harness ? 0 : config.afterMinutes * 60_000)).toISOString(),
      action: own ? "suggestion" : (STOPS[kind].auto ?? "retry"),
      attempt: input.sameStop + 1,
      of: config.max,
      ...(input.held ? { held: true } : {}),
      ...(suggestion ? { suggestion } : {}),
    },
  };
}

/** A suggestion to re-run what was re-run already, and the words that say a re-run was tried. */
const RERUN = /\bre-?run\b|\brun the failing tests again\b/i;
const RERAN = /\bre-?ran\b/i;

/**
 * The instruction the machine answers with: the stop's first option (else the table's) that does not repeat what already failed, an option it already
 * answered this stop with, or a re-run after the re-runs stayed red. Null when every one does: then a person decides. An empty string is a plain retry.
 */
export function pickSuggestion(facts: StopFacts, used: readonly string[]): string | null {
  const given = strings(facts.requested.options);
  const table = STOPS[stopKindOf(facts)].suggest;
  const candidates = [...new Set(given.length > 0 ? given : [table])];
  const done = new Set(used.map(normalise));
  const reran = strings(facts.requested.tried).some((t) => RERAN.test(t));
  const fresh = candidates.filter((c) => !done.has(normalise(c)) && !(reran && RERUN.test(c)));
  if (fresh.length > 0) return fresh[0]!;
  return candidates.length === 0 || (candidates.length === 1 && candidates[0] === "" && done.size === 0) ? "" : null;
}

/** The instruction the machine answers with: the stop's own first option, else the table's for its kind. */
export function suggestionOf(facts: StopFacts): string {
  const own = Array.isArray(facts.requested.options) ? facts.requested.options.find((o): o is string => typeof o === "string" && o.trim() !== "") : undefined;
  return own ?? STOPS[stopKindOf(facts)].suggest;
}

const FAULTS: ReadonlySet<string> = new Set(["change", "base", "environment", "harness", "unknown"]);
/** The reasons of stops the machine itself caused, for stops that name no fault of their own. */
const HARNESS_REASONS: readonly RegExp[] = [/^could not revert verifying's tests/i, /^stage loop crashed/i];
const strings = (value: unknown): string[] => (Array.isArray(value) ? value.filter((v): v is string => typeof v === "string" && v.trim() !== "") : []);

/** The contract's fields for a stop: what it gave, completed from the table. Never touches anything else in the gate's payload. */
export function explainGate(facts: StopFacts): Pick<GatePayload, "reason" | "options" | "fault" | "failing" | "tried"> {
  const kind = stopKindOf(facts);
  const stop = STOPS[kind];
  const conflicts = strings(facts.requested.conflicts);
  let reason = cleanReason(facts.reason);
  if (reason === "" && kind === "merge_conflict" && conflicts.length > 0) reason = `The ui-designer's commits conflict with the implementer's in ${conflicts.join(", ")}.`;
  if (reason === "") reason = `The card stopped${facts.resumeTo ? ` at ${facts.resumeTo}` : ""}.`;
  const given = strings(facts.requested.options);
  const options = given.length > 0 ? given : stop.auto !== null && personReason(facts, kind) === null ? [`${stop.suggest}${kind === "merge_conflict" && conflicts.length > 0 ? `. Conflicting files: ${conflicts.join(", ")}` : ""}`] : [];
  const stated = typeof facts.requested.fault === "string" && FAULTS.has(facts.requested.fault) ? (facts.requested.fault as GateFault) : null;
  const fault: GateFault = stated && stated !== "unknown" ? stated : HARNESS_REASONS.some((r) => r.test(reason)) ? "harness" : (stated ?? stop.fault);
  const failures = Array.isArray(facts.requested.failures) ? (facts.requested.failures as Array<{ line?: unknown }>) : [];
  const lastFailure = failures.length > 0 ? str(failures[failures.length - 1]?.line) : "";
  const failing = str(facts.requested.failing) || lastFailure;
  const tried = strings(facts.requested.tried);
  return { reason, options, fault, ...(failing ? { failing } : {}), ...(tried.length > 0 ? { tried } : {}) };
}

/** The automatic answers a card already had: the escalated gates the machine itself approved, in all, by the signature of the stop they answered, and the suggestions given for each. */
export function machineAnswers(approvals: ReadonlyArray<{ kind: string; decision: string | null; response: Record<string, unknown> | null }>): { total: number; bySignature: Map<string, number>; suggestions: Map<string, string[]> } {
  const bySignature = new Map<string, number>();
  const suggestions = new Map<string, string[]>();
  let total = 0;
  for (const a of approvals) {
    if (a.kind !== "escalated" || a.decision !== "approved" || a.response?.by !== "machine") continue;
    total += 1;
    const signature = typeof a.response.signature === "string" ? a.response.signature : "";
    bySignature.set(signature, (bySignature.get(signature) ?? 0) + 1);
    if (typeof a.response.suggestion === "string") suggestions.set(signature, [...(suggestions.get(signature) ?? []), a.response.suggestion]);
  }
  return { total, bySignature, suggestions };
}

/** A person asked to hold a gate that is not open, or that is not an escalation. */
export class NoGateToHoldError extends Error {
  constructor(readonly taskId: string) {
    super(`task ${taskId} has no open escalated gate to hold`);
    this.name = "NoGateToHoldError";
  }
}

/** How much of the machine's suggestion a record line keeps: every suggestion of STOPS fits whole (MD-003 made flaky_tests' longer than the old 160). */
export const AUTO_LINE_SUGGESTION_MAX = 300;

/** The automatic answers for the ship gate's record: how many, and one line each (what stopped, what the machine did). */
export function autoAnswerRecord(approvals: ReadonlyArray<{ kind: string; decision: string | null; response: Record<string, unknown> | null; requested: Record<string, unknown>; decidedAt: Date | null }>): { count: number; lines: string[] } | null {
  const answered = approvals.filter((a) => a.kind === "escalated" && a.decision === "approved" && a.response?.by === "machine");
  if (answered.length === 0) return null;
  const lines = answered.slice(-20).map((a) => {
    const stopped = cleanReason(str(a.requested.reason)) || "a stop";
    const did = str(a.response?.suggestion) || "ran the stage again";
    return `${a.decidedAt ? `${a.decidedAt.toISOString().slice(0, 16).replace("T", " ")} ` : ""}stopped: ${stopped.slice(0, 160)}; the machine: ${did.slice(0, AUTO_LINE_SUGGESTION_MAX)}`;
  });
  return { count: answered.length, lines };
}

/** The gate's configured clock, as `gates.escalated` in luna.yaml names it. */
export interface GateClock {
  auto_after_minutes: number;
  auto_max: number;
  auto_card_max: number;
}

export const clockOf = (config: GateClock): AutoPlanInput["config"] => ({ afterMinutes: config.auto_after_minutes, max: config.auto_max, cardMax: config.auto_card_max });

/**
 * What an escalated gate's payload is when it opens: the stage's own detail, the contract's fields completed (`reason`, `options`, `fault`, `failing`,
 * `tried`) and the automatic answer's plan (`auto`) or why there is none (`auto: null`, `autoOff`). The cleaned reason is returned too: the card and its
 * event say the same sentence the gate does.
 */
export function openGate(input: { facts: StopFacts; config: GateClock; approvals: Parameters<typeof machineAnswers>[0]; now: Date }): { requested: Record<string, unknown>; reason: string } {
  const explained = explainGate(input.facts);
  const requested = { ...input.facts.requested, ...explained };
  const facts: StopFacts = { ...input.facts, requested };
  const history = machineAnswers(input.approvals);
  const signature = stopSignature(facts);
  const planned = autoPlan({ facts, openedAt: input.now, config: clockOf(input.config), sameStop: history.bySignature.get(signature) ?? 0, onCard: history.total, held: false, used: history.suggestions.get(signature) ?? [] });
  return { requested: { ...requested, ...("auto" in planned ? { auto: planned.auto } : { auto: null, autoOff: planned.autoOff }) }, reason: explained.reason ?? input.facts.reason };
}
