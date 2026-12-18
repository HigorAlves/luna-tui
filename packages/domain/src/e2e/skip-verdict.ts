// When the browser agent's `skipped` answer is believable. The agent runs only when the change touches a rendered surface, so that
// alone cannot refuse it: a file under a web root can hold no page. What refuses it is a fact that says a page must be driven.

export interface SkipFacts {
  /** Approved scenarios the browser run grades (layer e2e, or all when the plan has no layers). */
  browserScenarios: number;
  /** The machine started the app, opened a preview, or holds a QA target: a page exists. */
  appStarted: boolean;
}

export type SkipJudgement = { ok: true } | { ok: false; reason: string };

export function skipAccepted(facts: SkipFacts): SkipJudgement {
  if (facts.browserScenarios > 0) {
    const n = facts.browserScenarios;
    return { ok: false, reason: `${n} approved browser scenario${n === 1 ? "" : "s"} still need a browser run` };
  }
  if (facts.appStarted) return { ok: false, reason: "the machine started the app, so a page exists" };
  return { ok: true };
}
