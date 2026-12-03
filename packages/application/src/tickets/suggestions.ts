// The person's answer to triage's suggested hours and labels. Accepting writes the chosen values through the planner's own write, as the person; it never
// overwrites a value that is set, and nothing here runs unless the person asks.
import type { PlanFieldsInput, PlanFields, TriageSuggestion } from "@hardness/contracts";

import type { Pipeline } from "@application/pipeline/pipeline.ts";
import type { Planner } from "./planner.ts";
import { Refusal } from "./refusal.ts";

export interface SuggestionDeps {
  pipeline: Pick<Pipeline, "get" | "settleSuggestion">;
  planner: Pick<Planner, "setPlan">;
  /** The ticket's hours and labels as they are now. */
  plan: (taskId: string) => Promise<Pick<PlanFields, "estimateMinutes" | "labels">>;
  /** Tells the stream the ticket changed. */
  changed: (taskId: string) => Promise<void>;
}

const same = (a: readonly string[], b: readonly string[]): boolean => a.length === b.length && a.every((id) => b.includes(id));

export class Suggestions {
  constructor(private readonly deps: SuggestionDeps) {}

  async accept(id: string, chosen: { estimateMinutes?: boolean | undefined; labels?: boolean | undefined }, ifMatch: number): Promise<TriageSuggestion> {
    const suggestion = (await this.deps.pipeline.get(id)).record?.suggestion;
    if (!suggestion) throw new Refusal(404, "no_suggestion", `task ${id} has no suggestion from triage`);
    if (suggestion.dismissedAt) throw new Refusal(409, "suggestion_dismissed", "the suggestion was dismissed");
    const fields = (["estimateMinutes", "labels"] as const).filter((field) => chosen[field] === true);
    if (fields.length === 0) throw new Refusal(400, "invalid_request", "choose estimateMinutes, labels or both");
    const missing = fields.find((field) => suggestion[field] === undefined);
    if (missing) throw new Refusal(409, "not_suggested", `triage did not suggest ${missing}`);
    const now = await this.deps.plan(id);
    const write: PlanFieldsInput = {};
    for (const field of fields) {
      if (field === "estimateMinutes") {
        if (now.estimateMinutes === null) write.estimateMinutes = suggestion.estimateMinutes!;
        else if (now.estimateMinutes !== suggestion.estimateMinutes) throw new Refusal(409, "already_set", "the estimate was set by a person: it is not overwritten");
      } else if (now.labels.length === 0) write.labels = suggestion.labels!;
      else if (!same(now.labels, suggestion.labels!)) throw new Refusal(409, "already_set", "labels were set by a person: they are not overwritten");
    }
    if (Object.keys(write).length > 0) await this.deps.planner.setPlan(id, write, ifMatch);
    const settled = await this.deps.pipeline.settleSuggestion(id, { accepted: fields });
    await this.deps.changed(id);
    return settled;
  }

  async dismiss(id: string): Promise<TriageSuggestion> {
    const settled = await this.deps.pipeline.settleSuggestion(id, { dismissed: true });
    await this.deps.changed(id);
    return settled;
  }
}
