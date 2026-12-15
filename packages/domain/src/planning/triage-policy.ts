// What triage does with each signal's confidence: proceed, flag it (shown at the plan gate) or ask the person.
// The bars are the diagram's `triage.confidence`, a flag band under each; a repo's `policy.decisions.triage_signals`
// wins per question. A filer's hints move a field's confidence by `hint_weight`, never past half. Pure.
import { type CardHints, type DecisionOverrides, type FactoryConfig, HINT_WEIGHT, PACKS, type TaskClassification } from "@hardness/contracts";

export type Verdict = "proceed" | "flag" | "ask";
export type TriageField = "kind" | "size" | "urgency" | "risk" | "archive";
export interface FieldVerdict {
  field: TriageField;
  verdict: Verdict;
  /** After a hint, when one was given; for urgency the lowest of its five sub-scores'. */
  confidence: number;
  /** The model's reading in words. */
  guess: string;
}

const SUB_SCORES = ["who", "what", "impact", "time", "demand"] as const;
const ORDER: Record<Verdict, number> = { proceed: 0, flag: 1, ask: 2 };
const round = (n: number) => Math.round(n * 1e6) / 1e6;

export interface TriageOptions {
  /** `policy.decisions.triage_signals`: bars by question name (`kind`, `size`, `who`... `risk_prelim`, `archive`). */
  overrides?: DecisionOverrides;
  /** What the filer said about the card; absent while the machine does not store them (wave 14). */
  hints?: CardHints;
}

const CAUTIOUS_SIZES = new Set(["L", "XL"]);

export function triageVerdicts(c: TaskClassification, config: FactoryConfig["triage"], options: TriageOptions = {}): Record<TriageField, FieldVerdict> {
  const weight = Math.min(config.hint_weight, HINT_WEIGHT);
  const bar = (question: string, proceed: number) => {
    const own = options.overrides?.[question];
    const p = own?.proceed ?? proceed;
    return { proceed: p, flag: own?.flag ?? round(p - config.flag_band) };
  };
  const hinted = (confidence: number, hint: string | undefined, reading: string | undefined): number => {
    if (hint === undefined || reading === undefined) return confidence;
    return hint.trim().toLowerCase() === reading.toLowerCase() ? confidence + (1 - confidence) * weight : confidence * (1 - weight);
  };
  const judge = (confidence: number, limits: { proceed: number; flag: number }): Verdict => (confidence >= limits.proceed ? "proceed" : confidence >= limits.flag ? "flag" : "ask");
  const signals = c.signals ?? {};
  const read = (name: string, fallback: number): number => signals[name]?.confidence ?? fallback;

  const kindConfidence = hinted(read("kind", c.kindConfidence ?? c.confidence), options.hints?.kind, c.kind);
  const sizeConfidence = hinted(read("size", c.confidence), options.hints?.size, c.sizeBucket);
  const riskConfidence = hinted(read("risk_prelim", c.confidence), options.hints?.risk, c.riskPrelim);
  const archiveConfidence = read("archive", c.confidence);

  // Urgency: each sub-score against its own bar; the field is the worst of them and shows the lowest confidence.
  const subs = SUB_SCORES.map((name) => ({ confidence: read(name, c.confidence), verdict: judge(read(name, c.confidence), bar(name, config.confidence.urgency)) }));
  const worstSub = subs.reduce((worst, s) => (ORDER[s.verdict] > ORDER[worst.verdict] ? s : worst), subs[0]!);
  const lowest = Math.min(...subs.map((s) => s.confidence));
  const urgencyConfidence = hinted(lowest, options.hints?.urgency, c.priority);
  const urgencyVerdict: Verdict = options.hints?.urgency === undefined ? worstSub.verdict : judge(urgencyConfidence, bar("who", config.confidence.urgency));

  // A person is asked only where a wrong guess costs something. A cautious guess (risk high, a large size) only adds checks and approvals, and urgency only orders
  // the queue: those go on with the guess, marked unsure, never a question.
  const neverAsk = (verdict: Verdict): Verdict => (verdict === "ask" ? "flag" : verdict);
  const sizeGuess = c.sizeBucket ?? String(c.size);
  const sizeVerdict = judge(sizeConfidence, bar("size", config.confidence.size));
  const riskVerdict = judge(riskConfidence, bar("risk_prelim", config.confidence.risk));

  return {
    kind: { field: "kind", verdict: judge(kindConfidence, bar("kind", config.confidence.kind)), confidence: kindConfidence, guess: c.kind },
    size: { field: "size", verdict: CAUTIOUS_SIZES.has(sizeGuess) ? neverAsk(sizeVerdict) : sizeVerdict, confidence: sizeConfidence, guess: sizeGuess },
    urgency: { field: "urgency", verdict: neverAsk(urgencyVerdict), confidence: urgencyConfidence, guess: c.priority ?? "unknown" },
    risk: { field: "risk", verdict: c.riskPrelim === "high" ? neverAsk(riskVerdict) : riskVerdict, confidence: riskConfidence, guess: c.riskPrelim ?? "unknown" },
    archive: { field: "archive", verdict: judge(archiveConfidence, bar("archive", config.confidence.archive)), confidence: archiveConfidence, guess: c.archive ? "yes" : "no" },
  };
}

export interface AskedQuestion {
  field: TriageField;
  guess: string;
  confidence: number;
  question: string;
  recommended: string;
}

/** "a, b or c": the kinds triage_signals can answer, from the pack's own criteria so the question cannot drift from them. */
const kindQ = PACKS.triage_signals.questions.kind;
const kinds = kindQ?.type === "choice" ? Object.keys(kindQ.criteria).map((k) => k.replace(/_/g, " ")) : [];
const KIND_LIST = kinds.length > 1 ? `${kinds.slice(0, -1).join(", ")} or ${kinds.at(-1)}` : kinds.join("");

const QUESTION: Record<TriageField, string> = {
  kind: `What kind of work is this: ${KIND_LIST}?`,
  size: "How big is the change: XS, S, M, L or XL?",
  urgency: "How urgent is it: P0 (now), P1, P2 or P3 (whenever)?",
  risk: "How risky is the change: low, medium or high?",
  archive: "Should this be archived instead of worked?",
};

/** The signal names the machine flagged, after the repo's policy: what the triage agent sees marked `flagged` (FI-003). A field at `ask`
 *  never reaches the agent, so it has no mark. Urgency is flagged on its lowest sub-score, the one that gave the field its confidence. */
export function flaggedSignals(verdicts: Record<TriageField, FieldVerdict>, c: TaskClassification): string[] {
  const signals = c.signals ?? {};
  const names: string[] = [];
  if (verdicts.kind.verdict === "flag") names.push("kind");
  if (verdicts.size.verdict === "flag") names.push("size");
  if (verdicts.urgency.verdict === "flag") {
    const subs = SUB_SCORES.filter((name) => signals[name]);
    const lowest = Math.min(...subs.map((name) => signals[name]!.confidence));
    names.push(...subs.filter((name) => signals[name]!.confidence === lowest));
  }
  if (verdicts.risk.verdict === "flag") names.push("risk_prelim");
  if (verdicts.archive.verdict === "flag") names.push("archive");
  return names;
}

/** One question to the person for each field at `ask`: the field, the triage signals' guess and how sure they were. The guess is the default. */
export function askedQuestions(verdicts: Record<TriageField, FieldVerdict>): AskedQuestion[] {
  return Object.values(verdicts)
    .filter((v) => v.verdict === "ask")
    .map((v) => ({ field: v.field, guess: v.guess, confidence: v.confidence, question: `${QUESTION[v.field]} The triage signals read it as ${v.field === "kind" ? "a " : ""}${v.guess}, ${v.confidence.toFixed(2)}`, recommended: v.guess }));
}

/** A field the person answered at triage's questions is that answer, sure (FI-004): the signals' next reading does not get to doubt it.
 *  An answer is read only when it is one of the field's own values (`bug`, `M`, `P1`, `high`, `yes`); anything else leaves the reading as it is. */
export function withPersonAnswers(c: TaskClassification, answers: ReadonlyArray<{ question: string; answer: string }>): TaskClassification {
  let out: TaskClassification = { ...c, signals: { ...(c.signals ?? {}) } };
  const sure = (name: string, answer: string | boolean) => (out.signals![name] = { answer, confidence: 1 });
  for (const { question, answer } of answers) {
    const field = (Object.keys(QUESTION) as TriageField[]).find((f) => question.startsWith(QUESTION[f]));
    const said = answer.trim();
    if (field === "kind") {
      const kind = said.toLowerCase().replace(/\s+/g, "_");
      if (kindQ?.type === "choice" && kind in kindQ.criteria) (out = { ...out, kind, kindConfidence: 1 }), sure("kind", kind);
    } else if (field === "size") {
      const size = said.toUpperCase();
      if (["XS", "S", "M", "L", "XL"].includes(size)) (out = { ...out, sizeBucket: size as NonNullable<TaskClassification["sizeBucket"]> }), sure("size", size);
    } else if (field === "urgency") {
      const priority = said.toUpperCase().slice(0, 2);
      if (["P0", "P1", "P2", "P3"].includes(priority)) {
        out = { ...out, priority: priority as NonNullable<TaskClassification["priority"]> };
        for (const name of SUB_SCORES) out.signals![name] = { answer: out.signals![name]?.answer ?? null, confidence: 1 };
      }
    } else if (field === "risk") {
      const risk = said.toLowerCase();
      if (["low", "medium", "high"].includes(risk)) (out = { ...out, riskPrelim: risk as NonNullable<TaskClassification["riskPrelim"]> }), sure("risk_prelim", risk);
    } else if (field === "archive") {
      const yes = /^(yes|y|true)\b/i.test(said);
      const no = /^(no|n|false)\b/i.test(said);
      if (yes || no) (out = { ...out, archive: yes }), sure("archive", yes);
    }
  }
  return out;
}
