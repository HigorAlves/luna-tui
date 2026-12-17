// triage_signals reads an issue once for the same text. The intake's own memory of an answered issue is in RAM, so after a restart
// every in-scope issue with no card was read again, on a metered engine. The classification is kept by the hash of what the pack reads.
import { type IssueContext, TaskClassification } from "@hardness/contracts";

import type { IssueClassifier } from "@application/agents/classify.ts";
import { type AnswerKeep, keepKey } from "@application/shared/ports/answer-keep.ts";

/** A classifier that asks the pack once for the same issue and options. A call that gave nothing (null) is never kept. */
export function keptClassifier(classifier: IssueClassifier, keep: AnswerKeep): IssueClassifier {
  return {
    async classify(issue: IssueContext, options) {
      const key = keepKey("triage_signals", [issue, options ?? null]);
      const kept = TaskClassification.safeParse(await keep.get(key));
      if (kept.success) return kept.data;
      const fresh = await classifier.classify(issue, options);
      if (fresh) await keep.set(key, fresh).catch(() => {});
      return fresh;
    },
  };
}
