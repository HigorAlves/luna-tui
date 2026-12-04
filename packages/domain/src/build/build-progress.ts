// How long a Build run has gone without improving anything (RFC 0014, Progress). Pure: facts in, minutes out; the watch gathers the facts and the clock.
//
// Progress is a slice that turned red, green or committed; a scenario reported red that was not; a new commit; a failing count of a command lower than
// the lowest so far on that command; a file touched that no earlier fact touched. Time is whatever monotonic clock the facts were stamped with (the
// watch uses `workingNow()`, which does not run while the host sleeps). The minutes a run waited for a run slot are never counted.
import type { GateFault } from "@hardness/contracts";

/** What a no-progress stop says first in the run's error, as `LOOP_STUCK` does for the loop guard. */
export const NO_PROGRESS = "the run made no progress";
/** What the next run gets after a stop on no progress or a repeated failure (the gate table and the stop's own option share it). */
export const NO_PROGRESS_SUGGESTION = "Read the last failing line first. Change what it names before you run a command again. If a locked test cannot pass, answer kind test_change.";

export type ProgressFact =
  | { at: number; kind: "slice"; id: number; status: string }
  | { at: number; kind: "commit"; sha: string }
  | { at: number; kind: "scenario_red"; key: string }
  | { at: number; kind: "failing"; command: string; count: number }
  /** A command that held a run slot ended, and whether it passed. */
  | { at: number; kind: "command"; command: string; ok: boolean }
  | { at: number; kind: "files"; files: readonly string[] }
  /** The run asked for a run slot and has none yet / was granted one: the minutes between are not the run's. */
  | { at: number; kind: "slot_waiting" }
  | { at: number; kind: "slot_granted" };

const MINUTE = 60_000;
const MOVED = new Set(["red", "green", "committed"]);
/** How often one command turning from failing to passing counts as progress. */
const MAX_TURNS = 3;

/** The time of the last progress, or `since` when there was none. */
export function lastProgressAt(since: number, facts: readonly ProgressFact[]): number {
  const slices = new Map<number, string>();
  const commits = new Set<string>();
  const reds = new Set<string>();
  const lowest = new Map<string, number>();
  const files = new Set<string>();
  const passing = new Map<string, boolean>();
  const turned = new Map<string, number>();
  let last = since;
  for (const fact of [...facts].sort((a, b) => a.at - b.at)) {
    let progressed = false;
    if (fact.kind === "slice") {
      progressed = MOVED.has(fact.status) && slices.get(fact.id) !== fact.status;
      slices.set(fact.id, fact.status);
    } else if (fact.kind === "commit") {
      progressed = !commits.has(fact.sha);
      commits.add(fact.sha);
    } else if (fact.kind === "scenario_red") {
      progressed = !reds.has(fact.key);
      reds.add(fact.key);
    } else if (fact.kind === "failing") {
      const before = lowest.get(fact.command);
      progressed = before !== undefined && fact.count < before;
      if (before === undefined || fact.count < before) lowest.set(fact.command, fact.count);
    } else if (fact.kind === "command") {
      // A command that failed and now passes; only so often, or one that flips back and forth would never stop.
      const turns = turned.get(fact.command) ?? 0;
      progressed = fact.ok && passing.get(fact.command) === false && turns < MAX_TURNS;
      if (progressed) turned.set(fact.command, turns + 1);
      passing.set(fact.command, fact.ok);
    } else if (fact.kind === "files") {
      for (const file of fact.files) {
        if (!files.has(file)) progressed = true;
        files.add(file);
      }
    }
    if (progressed) last = Math.max(last, fact.at);
  }
  return last;
}

/** The waits for a run slot as [from, to] intervals; a wait still open runs to `now`. */
function waits(facts: readonly ProgressFact[], now: number): Array<[number, number]> {
  const out: Array<[number, number]> = [];
  let open: number | null = null;
  for (const fact of [...facts].sort((a, b) => a.at - b.at)) {
    if (fact.kind === "slot_waiting" && open === null) open = fact.at;
    else if (fact.kind === "slot_granted" && open !== null) (out.push([open, fact.at]), (open = null));
  }
  if (open !== null) out.push([open, now]);
  return out;
}

export interface ProgressInput {
  /** When the run started, on the facts' clock. */
  since: number;
  now: number;
  facts: readonly ProgressFact[];
}

/** The working minutes since the run last improved something (or since it started), without the waits for a run slot. */
export function minutesSinceProgress(input: ProgressInput): number {
  const from = lastProgressAt(input.since, input.facts);
  let span = Math.max(0, input.now - from);
  for (const [start, end] of waits(input.facts, input.now)) span -= Math.max(0, Math.min(end, input.now) - Math.max(start, from));
  return Math.max(0, span) / MINUTE;
}

export interface NoProgressStop {
  /** The error the run ends with: it starts with `NO_PROGRESS`. */
  reason: string;
  failing?: string;
  tried: string[];
  /** The first is the machine's suggestion. */
  options: string[];
  fault: GateFault;
  minutes: number;
}

/** The stop for a run that has gone `limitMinutes` without progress; null while it has not, and always null when the limit is 0 (off). */
export function noProgressStop(input: ProgressInput & { limitMinutes: number; doing?: string; failing?: string; tried?: readonly string[] }): NoProgressStop | null {
  if (!(input.limitMinutes > 0)) return null;
  const minutes = minutesSinceProgress(input);
  if (minutes < input.limitMinutes) return null;
  const doing = input.doing?.trim();
  const reason = `${NO_PROGRESS}: nothing turned red, green or committed, no new file was touched, no failing command came to pass and no failing count fell in ${input.limitMinutes} minutes of work${doing ? `; it was last doing: ${doing.slice(0, 160)}` : ""}`;
  return {
    reason,
    ...(input.failing?.trim() ? { failing: input.failing.trim().slice(0, 300) } : {}),
    tried: (input.tried ?? []).filter((t) => t.trim() !== "").slice(0, 8),
    options: [NO_PROGRESS_SUGGESTION],
    fault: "unknown",
    minutes: Math.round(minutes * 10) / 10,
  };
}
