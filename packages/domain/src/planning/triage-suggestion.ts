// What triage suggests for the ticket's hours and labels (information only): the agent's two optional fields, checked by the machine. A figure out of
// range or a label the project does not have is dropped, never fixed or created; a value a person already set is never suggested over.
import { SUGGESTED_ESTIMATE_MAX, SUGGESTED_ESTIMATE_MIN, SUGGESTED_LABELS_MAX, type TriageSuggestion } from "@hardness/contracts";

export interface SuggestInput {
  /** The triage answer: what the agent wrote, unchecked. */
  answer: { suggestEstimateMinutes?: unknown; suggestLabels?: unknown };
  /** The project's labels: the only ones that may be suggested. */
  known: ReadonlyArray<{ id: string; name: string }>;
  /** What a person has set on the ticket already. */
  set: { estimateMinutes: boolean; labels: boolean };
  /** The suggestion of the record this one replaces. */
  previous: TriageSuggestion | undefined;
  model: string;
  at: string;
  /** The record's version this suggestion is made for. */
  version: number;
}

/** The suggestion for the new record, or undefined when there is nothing to suggest. A dismissed one stays as it is; an undismissed one is replaced. */
export function suggestionOf(input: SuggestInput): TriageSuggestion | undefined {
  if (input.previous?.dismissedAt) return input.previous;
  const asked = input.answer.suggestEstimateMinutes;
  const minutes = typeof asked === "number" && Number.isFinite(asked) ? Math.round(asked) : null;
  const estimateMinutes = !input.set.estimateMinutes && minutes !== null && minutes >= SUGGESTED_ESTIMATE_MIN && minutes <= SUGGESTED_ESTIMATE_MAX ? minutes : undefined;
  const said = Array.isArray(input.answer.suggestLabels) ? input.answer.suggestLabels : [];
  const ids = input.set.labels
    ? []
    : [...new Set(said.flatMap((l) => (typeof l === "string" ? [input.known.find((k) => k.id === l || k.name.toLowerCase() === l.trim().toLowerCase())?.id ?? []].flat() : [])))].slice(0, SUGGESTED_LABELS_MAX);
  if (estimateMinutes === undefined && ids.length === 0) return undefined;
  return { ...(estimateMinutes !== undefined ? { estimateMinutes } : {}), ...(ids.length > 0 ? { labels: ids } : {}), at: input.at, model: input.model, version: input.version };
}
