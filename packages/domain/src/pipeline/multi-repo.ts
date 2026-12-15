// One ticket worked across several repositories: the split's children each name their repository, and the origin's
// Jira issue follows all the parts as one. Pure.
import type { SplitChild } from "@hardness/contracts";

/** The candidate a child's `repo` names, in the candidate's own spelling; null when it names none or one that is not a candidate. */
export function childRepoOf(child: Pick<SplitChild, "repo">, candidates: readonly string[]): string | null {
  if (!child.repo) return null;
  const wanted = child.repo.toLowerCase();
  return candidates.find((c) => c.toLowerCase() === wanted) ?? null;
}

/** The one other repository a plan is entirely for: every step reaches it (a title `gatherapi: …` or a file under `gatherapi/`) and none stays
 *  in the card's own (a step that names no repository counts as the card's own). The card moves there instead of being split. Null otherwise. */
export function planOnlyIn(steps: readonly PlanStepFiles[], candidates: readonly string[], own: string | null): string | null {
  if (candidates.length < 2 || !own || steps.length === 0) return null;
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  const others = candidates.filter((c) => shortOf(c) !== shortOf(own));
  const reachOf = (step: PlanStepFiles): string | null => {
    const head = (step.title ?? step.description ?? "").trim().toLowerCase().replace(/^`/, "");
    const files = [...(step.touchpoints ?? []), ...(step.files ?? [])].map((f) => f.replace(/^(\.\/)+/, "").toLowerCase());
    return others.find((o) => head.startsWith(`${shortOf(o)}:`) || head.startsWith(`${shortOf(o)}\`:`) || (files.length > 0 && files.every((f) => f.startsWith(`${shortOf(o)}/`)))) ?? null;
  };
  const reached = steps.map(reachOf);
  if (reached.some((r) => r === null)) return null;
  const distinct = [...new Set(reached)];
  return distinct.length === 1 ? distinct[0]! : null;
}

/** A split across repositories whose parts name no `repo`: each such part gets the candidate its files start with (`gatherapi/routes/…` in
 *  gatherapi), else the card's own repository, so no part lands in the wrong checkout. A part that names one keeps it; a split over one
 *  repository is left as it is. */
export function inferChildRepos<T extends Pick<SplitChild, "repo" | "files_hint">>(children: readonly T[], candidates: readonly string[], own: string | null): T[] {
  if (candidates.length < 2) return [...children];
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  return children.map((c) => {
    if (c.repo) return c;
    const named = candidates.find((slug) => c.files_hint.some((f) => f.toLowerCase().startsWith(`${shortOf(slug)}/`)));
    const repo = named ?? own ?? undefined;
    return repo ? { ...c, repo } : c;
  });
}

/** What is wrong with the children's repositories. The issue never repeats the model's words: they go back to the model and to a person. */
export function validateChildRepos(children: readonly Pick<SplitChild, "repo">[], candidates: readonly string[]): string[] {
  return children.flatMap((c, i) => (c.repo && childRepoOf(c, candidates) === null ? [`child ${i + 1} names a repository that is not one of this ticket's repositories`] : []));
}

/** A plan step as far as this check reads it: its title or description, and the files it names. */
export interface PlanStepFiles {
  title?: string;
  description?: string;
  touchpoints?: readonly string[];
  files?: readonly string[];
}

/** The ticket's repositories one plan reaches, its own first in the candidates' order, when it reaches another one; else none.
 *  A planner can write one plan for two repositories (a step titled `gatherapi: …`, or a file under `gatherapi/`) instead of
 *  naming them in `repos`: a card works in its own checkout only, so such a plan must be cut into one part per repository. */
export function reposPlanReaches(steps: readonly PlanStepFiles[], candidates: readonly string[], own: string | null): string[] {
  if (candidates.length < 2 || !own) return [];
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  const ownShort = shortOf(own);
  const others = candidates.filter((c) => shortOf(c) !== ownShort);
  const reached = others.filter((other) => {
    const name = shortOf(other);
    return steps.some((step) => {
      const head = (step.title ?? step.description ?? "").trim().toLowerCase().replace(/^`/, "");
      const files = [...(step.touchpoints ?? []), ...(step.files ?? [])].map((f) => f.replace(/^(\.\/)+/, "").toLowerCase());
      return head.startsWith(`${name}:`) || head.startsWith(`${name}\`:`) || files.some((f) => f.startsWith(`${name}/`));
    });
  });
  if (reached.length === 0) return [];
  return candidates.filter((c) => shortOf(c) === ownShort || reached.includes(c));
}

export interface UmbrellaPart {
  state: string;
  /** The part's PR: none yet, open, or merged. */
  pr: "none" | "open" | "merged";
  /** The part waits on a person (an escalation or a gate). */
  waiting: boolean;
}

export type UmbrellaState = "in_progress" | "in_review" | "done" | "blocked";

/** Where the whole ticket is, from its parts: null until a part starts. Done only when every part merged. */
export function umbrellaState(parts: readonly UmbrellaPart[]): UmbrellaState | null {
  if (parts.length === 0 || parts.every((p) => p.state === "draft")) return null;
  if (parts.every((p) => p.pr === "merged")) return "done";
  if (parts.some((p) => p.waiting)) return "blocked";
  if (parts.every((p) => p.pr !== "none")) return "in_review";
  return "in_progress";
}
