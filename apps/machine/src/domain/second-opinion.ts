// Whether Verify's review had its second opinion (`delegate` with the second-opinion helper), as its report says it. Pure.
import type { HelperRun } from "@hardness/contracts";

export interface SecondOpinion {
  status: "full" | "partial" | "missing";
  /** Why there is none, or what a partial one did not read. */
  reason?: string;
  notCovered?: string[];
}

/** From the helpers the reviewer's run asked; null when it had none to ask (no credential for one, or an older runner), so nothing is said. */
export function secondOpinionOf(helpers: unknown): SecondOpinion | null {
  if (!Array.isArray(helpers)) return null;
  const asked = (helpers as HelperRun[]).filter((h) => h.role === "second-opinion");
  if (asked.some((h) => h.status === "answered")) return { status: "full" };
  const part = asked.find((h) => h.status === "partial");
  if (part) return { status: "partial", ...(part.notCovered?.length ? { notCovered: part.notCovered } : {}) };
  return { status: "missing", reason: asked.at(-1)?.error ?? "the reviewer did not ask for one" };
}

/** The report's line for a second opinion that was not whole; null for one that was. A note, never a failure: the review stands on its own. */
export function secondOpinionNote(opinion: SecondOpinion | null): { title: string; body: string } | null {
  if (!opinion || opinion.status === "full") return null;
  if (opinion.status === "missing") return { title: "this review had no second opinion", body: `One reviewer read the change. ${opinion.reason ?? ""}`.trim() };
  return { title: "this review's second opinion covered a part of the change", body: opinion.notCovered?.length ? `Not read by the second reviewer: ${opinion.notCovered.join("; ")}` : "The second reviewer used its turns before it had read everything." };
}
