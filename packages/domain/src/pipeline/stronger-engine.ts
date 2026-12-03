// Whether a too_complex stop earns the pack's stronger engine for one run. The stronger engine is for difficulty: a run that tried a slice
// and could not make it green. It is not for a stop that is only a budget being reached while slices were landing (a size problem a
// stronger model does not shorten), and not for one that came from the environment. Pure; the facts come from the machine's own rows.

/** Reds at the end of the ledger, with no green or commit since, that count as real attempts on one slice. */
export const DIFFICULTY_REDS = 2;

export interface StrongerEvidence {
  /** Reds at the end of the ledger's story with no green or commit since (`buildBudget`). */
  consecutiveReds: number;
  /** The run committed at least one slice the run before it had not: the work was landing. */
  progressed: boolean;
  /** The run's failures were the environment's (a tool or the sandbox, not the code). */
  environmental: boolean;
  /** Which budget limit was reached, when the stop is the budget's. Kept for the reason; the ledger decides. */
  budgetSpent: "iterations" | "tokens" | "minutes" | null;
}

export type StrongerVerdict = { warranted: true } | { warranted: false; why: string };

export function strongerVerdict(evidence: StrongerEvidence): StrongerVerdict {
  if (evidence.environmental) return { warranted: false, why: "the failures were the environment's, which a stronger engine does not change" };
  if (evidence.progressed) return { warranted: false, why: `${evidence.budgetSpent ? `the ${evidence.budgetSpent} budget was reached` : "the run stopped"} while slices were still landing: a size problem, not a difficulty one` };
  if (evidence.consecutiveReds < DIFFICULTY_REDS) return { warranted: false, why: `no slice shows real attempts (${evidence.consecutiveReds} red${evidence.consecutiveReds === 1 ? "" : "s"} in a row at the end, ${DIFFICULTY_REDS} needed)${evidence.budgetSpent ? `; the stop is the ${evidence.budgetSpent} budget` : ""}` };
  return { warranted: true };
}
