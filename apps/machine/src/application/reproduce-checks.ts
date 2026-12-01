// A CI finding's reproduce command, as one more check of the card. ci_watch stores it (validated) in its result's `detail.reproduce`; Build's regression
// sweep and Verify add each entry to the checks they run. It is read from the machine's own stored result (never from anything Build wrote), checked again
// against the repository's own commands at the moment it is used, and gone once the card's latest ci_watch result holds none (a later green CI).
import type { CheckSpec } from "@hardness/contracts";

import { reproduceOf } from "../domain/command-check.ts";

export interface ReproduceChecksDeps {
  /** The card's latest ci_watch finish, as the machine stored it. */
  latest: (taskId: string) => Promise<{ detail?: Record<string, unknown> } | null | undefined>;
  /** The repository's own commands, read from the user's checkout (`readRepoCommands`), never from the card's folder. */
  commands: (repoPath: string) => Promise<string[]>;
}

/** The hint that lets the regression sweep take the check: a command CI failed on is always one to run. */
const SWEEP_MINUTES = 0.001;
const NAME_MAX = 80;

/** The repository's own checks and the card's reproduce checks: one list. A reproduce check that is a command the list already runs (same line, same folder) is not added twice. A repository with no declared list stays with none (its checks are detected). */
export function withReproduce(checks: CheckSpec[] | null, reproduced: readonly CheckSpec[]): CheckSpec[] | null {
  if (!checks || reproduced.length === 0) return checks;
  return [...checks, ...reproduced.filter((r) => !checks.some((c) => c.run === r.run && (c.cwd ?? ".") === (r.cwd ?? ".")))];
}

export async function reproduceChecksOf(
  deps: ReproduceChecksDeps,
  task: { id: string; repoPath: string | null },
  emit?: (kind: "ci.reproduce_dropped", payload: Record<string, unknown>) => Promise<unknown> | void,
): Promise<CheckSpec[]> {
  if (!task.repoPath) return [];
  const stored = (await deps.latest(task.id).catch(() => null))?.detail?.reproduce;
  if (!Array.isArray(stored) || stored.length === 0) return [];
  const known = await deps.commands(task.repoPath).catch(() => null);
  const checks: CheckSpec[] = [];
  const seen = new Set<string>();
  for (const entry of stored) {
    if (!entry || typeof entry !== "object") continue;
    const { name, command, cwd } = entry as Record<string, unknown>;
    if (typeof command !== "string") continue;
    const label = typeof name === "string" && name.trim() !== "" ? name.trim() : "ci: job";
    const checked = known ? reproduceOf({ command, cwd: typeof cwd === "string" ? cwd : "" }, known) : null;
    if (!checked) {
      await emit?.("ci.reproduce_dropped", { name: label.slice(0, NAME_MAX), command: command.slice(0, 300), why: known ? "no longer one of the repository's own commands, or it has shell syntax" : "the repository's own commands could not be read" });
      continue;
    }
    const key = `${checked.cwd}\n${checked.command}`;
    if (seen.has(key)) continue;
    seen.add(key);
    checks.push({ name: label.slice(0, NAME_MAX), run: checked.command, ...(checked.cwd === "." ? {} : { cwd: checked.cwd }), minutes: SWEEP_MINUTES });
  }
  return checks;
}
