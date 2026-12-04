// Whether the text read off a film or screenshots shows a credential or personal data, when no pattern said so: the typed decision frame_privacy.
// The machine flattens and caps what the model sees; the text is data, rendered as such by the decision's context.
import type { DecisionOverrides } from "@hardness/contracts";

import { redact } from "@hardness/domain/shared";
import { type TruthSink, frameCredentialTruth } from "@application/agents/decision-truth.ts";
import { type Decide, judgeCheck } from "@application/verify/stages/check-decide.ts";

const TEXTS_MAX = 40;
const TEXT_CAP = 1000;

/** The distinct on-screen texts, each on one line. A text over 1000 characters is split into parts of 1000, so no text is left unseen. */
export function privacyTexts(frames: readonly { text: string }[]): string[] {
  const seen = new Set<string>();
  for (const f of frames) {
    const flat = f.text.replace(/\s+/g, " ").trim();
    for (let at = 0; at < flat.length; at += TEXT_CAP) seen.add(flat.slice(at, at + TEXT_CAP));
  }
  return [...seen];
}

/** `clear` only when every batch of 40 texts is `none` at the proceed bar; `exposed` when any batch is anything else; `not_judged` when there is no decision to ask or it failed (the pattern check stands). */
export async function judgePrivacy(decide: Decide | null, overrides: Record<string, DecisionOverrides>, texts: string[], repoPath: string | null, teach?: { truth: TruthSink | null | undefined; taskId?: string | undefined }): Promise<"clear" | "exposed" | "not_judged"> {
  if (texts.length === 0) return "clear";
  let notJudged = false;
  for (let at = 0; at < texts.length; at += TEXTS_MAX) {
    const batch = texts.slice(at, at + TEXTS_MAX);
    const { verdict, answer, recordId } = await judgeCheck(decide, "frame_privacy", { kind: "frames", frames: { texts: batch } }, repoPath, overrides);
    if (verdict === "skipped" || !answer) {
      notJudged = true;
      continue;
    }
    // The secrets redactor matching the text is a fact: a credential was on screen. Not matching proves nothing.
    const derived = frameCredentialTruth(batch.some((text) => redact(text) !== text));
    if (derived && recordId && teach?.truth) await teach.truth.learned({ pack: "frame_privacy", recordId, label: derived.label, kind: derived.kind, source: derived.source, ...(teach.taskId ? { taskId: teach.taskId } : {}) }).catch(() => {});
    const exposure = answer.exposure as { choice?: unknown } | undefined;
    if (!(exposure?.choice === "none" && verdict === "proceed")) return "exposed";
  }
  return notJudged ? "not_judged" : "clear";
}
