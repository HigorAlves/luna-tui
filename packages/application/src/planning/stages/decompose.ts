// The decomposition loop (wave 15): proposes the children of a split, checks them by script, then asks split_check.
// It makes nothing: no card, no ticket, no event. It ends in a list a person will read at the split gate (with what
// split_check still objects to, if anything), or in a reason a person will read instead. Limits (rounds, children)
// come from the repository's luna.yaml, by the caller.
import { type DecisionOverrides, DecomposeAnswer, PACKS, type SizeLimits, type SplitChild, type SplitContext, applyPolicy } from "@hardness/contracts";

import { safe } from "@hardness/domain/shared";
import { splitFacts, validateChildRepos } from "@hardness/domain/pipeline";
import { recordIdOf } from "@application/agents/decision-truth.ts";

export interface DecomposeDeps {
  /** One agent run of `decompose` on the split context; its answer is read as a `DecomposeAnswer`. */
  decompose: (context: SplitContext) => Promise<Record<string, unknown>>;
  /** One `split_check` decision; null leaves the script alone to decide. */
  check: ((context: SplitContext) => Promise<Record<string, unknown>>) | null;
  /** The repository's bars for split_check. */
  bars: Record<string, DecisionOverrides[string]> | undefined;
  /** Where a round that gave nothing to read says why; the console by default. */
  log?: (line: string) => void;
}

export interface DecomposeInput {
  origin: { title: string; text: string; criteria: { id: string; text: string }[] };
  files: { path: string; role?: string }[];
  limits: Pick<SizeLimits, "target" | "hard" | "maxChildren" | "maxRounds">;
  /** A person's comment when the split was sent back, for a new set of rounds. */
  note?: string;
  /** The steps of the plan that was over the limit, when the split follows a plan. */
  planSteps?: { description: string; files: string[]; est_loc: number }[];
  /** The ticket's repositories (`owner/name`) when it spans several: each child names the one it changes. */
  repos?: string[];
  /** Each of those repositories' top-level folders and stack: shown to the decomposer, and used to tell which repository a part's files are in. */
  repoFacts?: { slug: string; folders: string[]; kind?: string }[];
}

export type DecomposeResult =
  /** `objections`: the script passed this split and split_check did not. A person reads them and decides. */
  | { ok: true; children: SplitChild[]; rounds: number; judged: boolean; recordId?: string; objections?: string[] }
  | { ok: false; reason: string; children: SplitChild[]; issues: string[]; rounds: number };

/** What a "no" from split_check says to the next round: fixed words, never the model's own. */
const CHECK_SENTENCES: Record<string, string> = {
  covers: "the children together leave something out of the original",
  no_overlap: "a piece of the work is in more than one child",
  stand_alone: "a child cannot be merged and tested on its own",
};

/** What a doubtful "yes" from split_check says to the next round: the check was not sure, which is not a defect. */
const UNSURE_SENTENCES: Record<string, string> = {
  covers: "the children together do everything the original asks",
  no_overlap: "every piece of the work is in exactly one child",
  stand_alone: "each child can be merged and tested on its own",
};

/** What a round with no answer to read says to the next one. */
const UNREADABLE = "the last answer could not be read as a list of children";

const cap = (text: string, max: number): string => safe(text).slice(0, max);

export async function decompositionLoop(deps: DecomposeDeps, input: DecomposeInput): Promise<DecomposeResult> {
  const { limits } = input;
  const origin = {
    title: cap(input.origin.title, 500),
    text: cap(input.origin.text, 4000),
    criteria: input.origin.criteria.slice(0, 20).map((c) => ({ id: cap(c.id, 20), text: cap(c.text, 500) })),
  };
  const files = input.files.slice(0, 40).map((f) => ({ path: cap(f.path, 300), ...(f.role ? { role: cap(f.role, 100) } : {}) }));
  const note = input.note ? cap(input.note, 2000) : undefined;
  const limit = { target: limits.target, hard: limits.hard, maxChildren: limits.maxChildren };
  const planSteps = (input.planSteps ?? []).slice(0, 30).map((s) => ({ description: cap(s.description, 500), files: s.files.slice(0, 20).map((f) => cap(f, 300)), est_loc: Number.isFinite(s.est_loc) ? s.est_loc : 0 }));

  const repos = (input.repos ?? []).slice(0, 10).map((r) => cap(r, 200));
  const repoFacts = (input.repoFacts ?? []).slice(0, 10).map((f) => ({ slug: cap(f.slug, 200), folders: f.folders.slice(0, 40).map((d) => cap(d, 200)), ...(f.kind ? { kind: cap(f.kind, 200) } : {}) }));
  const folders = Object.fromEntries(repoFacts.map((f) => [f.slug, f.folders]));

  let children: SplitChild[] = [];
  let issues: string[] = [];
  /** The last split the script passed and split_check objected to. */
  let objected: { children: SplitChild[]; objections: string[] } | null = null;
  for (let round = 1; round <= limits.maxRounds; round++) {
    const context: SplitContext = { origin, files, limit, children, round, ...(issues.length ? { issues } : {}), ...(note ? { note } : {}), ...(planSteps.length ? { planSteps } : {}), ...(repos.length ? { repos } : {}), ...(repoFacts.length ? { repoFacts } : {}) };
    let parsed: ReturnType<typeof DecomposeAnswer.safeParse> | null = null;
    let why = "";
    try {
      parsed = DecomposeAnswer.safeParse(await deps.decompose(context));
      if (!parsed.success) why = parsed.error.issues.map((i) => `${i.path.join(".") || "answer"}: ${i.message}`).join("; ");
    } catch (error) {
      why = error instanceof Error ? error.message : String(error);
    }
    if (!parsed?.success) {
      (deps.log ?? console.warn)(`decompose round ${round} gave no list of children: ${cap(why, 500)}`);
      // What the checks found stays: the answer that would have corrected it never arrived.
      issues = [...issues.filter((i) => i !== UNREADABLE), UNREADABLE];
      continue;
    }
    const facts = splitFacts(parsed.data.children, origin, { hard: limits.hard, maxChildren: limits.maxChildren });
    children = facts.children;
    issues = [...facts.issues, ...(repos.length ? validateChildRepos(children, repos, folders) : [])];
    if (issues.length > 0) continue;
    if (!deps.check) return { ok: true, children, rounds: round, judged: false };

    let checked: Record<string, unknown> | null = null;
    let verdicts: Record<string, string> = {};
    try {
      checked = await deps.check({ ...context, children, issues: [] });
      // An answer that leaves a question out cannot be judged: the script alone decides.
      verdicts = applyPolicy({ questions: PACKS.split_check.questions, policy: PACKS.split_check.policy }, checked, deps.bars).verdicts;
    } catch {
      checked = null;
    }
    if (!checked) return { ok: true, children, rounds: round, judged: false };
    const answered = checked;
    const found = Object.keys(PACKS.split_check.questions).flatMap((q) => {
      const value = (answered[q] as { value?: unknown } | undefined)?.value;
      // A sure "no" is a defect. An unsure answer, either way, is a doubt: the decomposer is told the check was not sure, not that a child is wrong.
      if (verdicts[q] === "ask") {
        const doubt = `the split check was not sure that ${UNSURE_SENTENCES[q] ?? q}`;
        return [{ person: doubt, decomposer: `${doubt}. Check each child again; change only a child that fails, and answer with the whole list.` }];
      }
      const defect = CHECK_SENTENCES[q] ?? `${q}: the check was not satisfied`;
      return value !== true ? [{ person: defect, decomposer: defect }] : [];
    });
    if (found.length === 0) {
      const recordId = recordIdOf(answered);
      return { ok: true, children, rounds: round, judged: true, ...(recordId ? { recordId } : {}) };
    }
    issues = found.map((f) => f.decomposer);
    objected = { children, objections: found.map((f) => f.person) };
  }
  // split_check is a judgement, and one that never gives way would leave a sound split nobody can approve. No record id: an approval here overrides the check.
  if (objected) return { ok: true, ...objected, rounds: limits.maxRounds, judged: true };
  return { ok: false, reason: `no valid split after ${limits.maxRounds} rounds`, children, issues, rounds: limits.maxRounds };
}
