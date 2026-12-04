// The files that hold a Slack card's or a Slack questionnaire's text, and clearing them. Only regular files under the machine's own state are
// touched, by names the machine gives: a link is never followed, and an id that is no id clears nothing.
import { lstat, readFile, readdir, rename, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { slackItemId } from "@hardness/domain/slack";
import { clearedText } from "@hardness/domain/slack";
import { COMPLIANCE_DIR, type ComplianceDrafts } from "@application/compliance/compliance-drafts.ts";
import { writeTruthFile } from "@application/agents/ground-truth.ts";
import { STAGE_FILE } from "@hardness/contracts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** What a run folder holds of its input and its model's words. Media, evidence (`files/`) and check logs stay. */
const RUN_FILES = new Set([STAGE_FILE.input, STAGE_FILE.result, STAGE_FILE.events, STAGE_FILE.ledger, "transcript.log"]);
const TEXT_FILE = /\.(?:jsonl?|md|txt|log)$/;
const DEPTH = 6;

const isDir = async (path: string): Promise<boolean> => (await lstat(path).catch(() => null))?.isDirectory() ?? false;
const isFile = async (path: string): Promise<boolean> => (await lstat(path).catch(() => null))?.isFile() ?? false;

async function clearRun(dir: string, inText: boolean, depth: number): Promise<void> {
  if (depth > DEPTH) return;
  for (const name of await readdir(dir)) {
    const path = join(dir, name);
    if (await isDir(path)) {
      if (name !== "files") await clearRun(path, inText || name === "in" || name === "out", depth + 1);
    } else if ((RUN_FILES.has(name) || (inText && TEXT_FILE.test(name))) && (await isFile(path))) await rm(path);
  }
}

/** The run folders (and the sub-runs named after them), the agent's session and the truth files of one card. */
export async function clearCardFiles(stateDir: string, taskId: string, runIds: string[]): Promise<void> {
  if (!UUID.test(taskId) || runIds.some((id) => !UUID.test(id))) throw new Error("a card or run id that is no id");
  const runs = join(stateDir, "runs");
  for (const name of await readdir(runs).catch(() => [] as string[])) {
    if (runIds.some((id) => name === id || name.startsWith(`${id}-`)) && (await isDir(join(runs, name)))) await clearRun(join(runs, name), false, 0);
  }
  const session = join(stateDir, "tasks", taskId, "session");
  if (await isDir(session)) await rm(session, { recursive: true, force: true });
  const truth = join(stateDir, "ground-truth");
  for (const kind of await readdir(truth).catch(() => [] as string[])) {
    if (!(await isDir(join(truth, kind)))) continue;
    for (const name of await readdir(join(truth, kind))) {
      const path = join(truth, kind, name);
      if (!name.startsWith(taskId) || !name.endsWith(".json") || !(await isFile(path))) continue;
      const body = await readFile(path, "utf8").then((text) => JSON.parse(text) as object).catch(() => null);
      if (body !== null) await writeTruthFile(stateDir, kind, name, clearedText(body));
    }
  }
}

const PREFIX = "questionnaire:slack:";

/** The questionnaires from Slack that a person settled before `cutoff` and whose thread is not kept: the answers out of the draft, the questions out
 *  of the copy kept beside it. The draft stays, so the thread is not answered again. Answers a person approved into a wiki's answer bank stay there. */
export async function clearQuestionnaires(stateDir: string, drafts: Pick<ComplianceDrafts, "list" | "clear">, kept: (thread: string) => boolean, cutoff: Date): Promise<number> {
  const held = new Map((await drafts.list()).filter((d) => d.id.startsWith(PREFIX)).map((d) => [d.id.slice(PREFIX.length), d]));
  const due = (thread: string, at: number): boolean => {
    const draft = held.get(thread);
    if (kept(thread)) return false;
    return draft ? (draft.status === "posted" || draft.status === "ignored") && new Date(draft.updatedAt).getTime() < cutoff.getTime() : at < cutoff.getTime();
  };
  const cleared = new Set<string>();
  // The copies first: a draft that was cleared has a new time of change, and its copy would wait another 30 days.
  const dir = join(stateDir, COMPLIANCE_DIR, "questionnaires");
  for (const name of await readdir(dir).catch(() => [] as string[])) {
    const path = join(dir, name);
    if (!name.endsWith(".json") || !(await isFile(path))) continue;
    const body = await readFile(path, "utf8").then((text) => JSON.parse(text) as Record<string, unknown>).catch(() => null);
    const reply = body?.reply as { kind?: unknown; channel?: unknown; ts?: unknown; workspace?: unknown } | undefined;
    if (!body || body.source !== "slack" || reply?.kind !== "slack_thread" || (body.markdown === "" && body.hint === "")) continue;
    const thread = slackItemId(typeof reply.workspace === "string" ? reply.workspace : null, String(reply.channel), String(reply.ts));
    if (!due(thread, (await lstat(path)).mtimeMs)) continue;
    await writeFile(`${path}.tmp`, JSON.stringify({ ...body, markdown: "", hint: "", requester: null }), { mode: 0o600 });
    await rename(`${path}.tmp`, path);
    cleared.add(thread);
  }
  for (const [thread, draft] of held) {
    if (draft.text === "" || !due(thread, 0)) continue;
    await drafts.clear(draft.id);
    cleared.add(thread);
  }
  return cleared.size;
}
