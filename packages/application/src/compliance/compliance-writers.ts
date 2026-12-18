// The writers of a questionnaire draft's targets (RFC 0008, wave 3): the filled text back to the Jira
// issue, and each approved answer to the wiki's answer bank. A post is made once per text: a mark kept under the state dir records each chunk that went out,
// so an approve that failed on a later target posts nothing twice when it is tried again.
import { createHash } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import { access } from "node:fs/promises";
import { join } from "node:path";

import { bankPage, chunkText, parseFilled } from "@hardness/domain/compliance";
import { COMPLIANCE_DIR, type TargetWriters, commitMessage } from "./compliance-drafts.ts";
import type { Jira } from "@application/jira/jira.ts";
import type { Wiki } from "./wiki.ts";

/** Well under Jira's 32,767-character comment. */
export const JIRA_CHUNK = 30_000;

export interface QuestionnaireWriterDeps {
  wiki: Wiki;
  /** The client of the site a target names; none named, the only one. */
  jira: (site?: string) => Pick<Jira, "comment">;
  stateDir: string;
  now?: () => Date;
  jiraLimit?: number;
}

export function questionnaireWriters(deps: QuestionnaireWriterDeps): Pick<TargetWriters, "answer_bank" | "jira_comment"> {
  const now = deps.now ?? (() => new Date());
  const dir = join(deps.stateDir, COMPLIANCE_DIR, "posted");
  const keyOf = (parts: string[]) => createHash("sha256").update(parts.join("\u0000")).digest("hex").slice(0, 32);
  const done = (key: string) => access(join(dir, key)).then(() => true, () => false);
  const mark = async (key: string) => {
    await mkdir(dir, { recursive: true });
    await writeFile(join(dir, key), "");
  };
  /** Sends each chunk once: a chunk with a mark is skipped, and a mark is written as soon as its chunk is out. A mark names the whole text too, so an edited text posts again complete and in order. */
  async function sendOnce(where: string[], text: string, limit: number, send: (chunk: string) => Promise<unknown>): Promise<void> {
    const chunks = chunkText(text, limit);
    const whole = createHash("sha256").update(text).digest("hex");
    for (const [i, chunk] of chunks.entries()) {
      const key = keyOf([...where, whole, String(i), String(chunks.length), chunk]);
      if (await done(key)) continue;
      await send(chunk);
      await mark(key);
    }
  }

  return {
    async answer_bank(draft, target) {
      const approvedAt = now().toISOString();
      const pages = parseFilled(draft.text).map((a) => bankPage(a.question, a.answer, a.sources, approvedAt, draft.title));
      if (pages.length === 0) return;
      await deps.wiki.writePages(target.repo, pages, commitMessage(draft));
    },

    async jira_comment(draft, target) {
      const jira = deps.jira(target.site);
      await sendOnce(["jira", draft.id, target.key], draft.text, deps.jiraLimit ?? JIRA_CHUNK, async (chunk) => void (await jira.comment(target.key, chunk)));
    },
  };
}
