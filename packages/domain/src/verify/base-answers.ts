// What a check answered on a base commit, and how long that answer holds. Build's comparison and Verify's both ask the base whether a failing
// check fails there too; the answers are the base branch's, computed by the machine in a clone of it, so both read and write one store
// (packages/adapters/src/fs/base-answer-store.ts). Pure.

/** Whether a check fails on the base too, and when that was asked. */
export interface BaseAnswer {
  /** The check failed on that commit. */
  red: boolean;
  at: number;
  /** What it printed when it failed (capped), so each card compares its own failing lines with it. */
  output?: string;
  /** A check that reads only the code (lint, types, format): its answer lasts `STEADY_TTL_MS`. */
  steady?: boolean;
}

/** How much of a failing base run is kept to compare against: the end of it, where runners print what failed. */
export const BASE_OUTPUT_CAP = 200_000;

/** Where answers are kept: a `Map` does for a process, the machine's store for the disk. */
export interface BaseAnswerCache {
  get(key: string): BaseAnswer | undefined | Promise<BaseAnswer | undefined>;
  set(key: string, answer: BaseAnswer): unknown;
}

/** A green answer holds for a while (a base commit does not change). A red one holds as long, not for hours: a red can be the environment's (a service that was down), fixed without the image or the commit changing, so a later retry must ask again. Half an hour is long enough that the checks that are always red on a base are not run again for every card and sweep. */
export const GREEN_TTL_MS = 30 * 60_000;
export const RED_TTL_MS = 30 * 60_000;
/** A lint, type or format check reads only the code: no service or network it could be waiting on, so its answer for a (base, image) holds for
 *  hours, red or green, and a later round asks nothing again. */
export const STEADY_TTL_MS = 6 * 60 * 60_000;
/** The checks that read only the code. */
export const STEADY_CHECK = /lint|type-?check|check-types|tsc|format|fmt|prettier|eslint|biome/i;

/** Whether the check (by its name and command line) reads only the code. */
export const isSteadyCheck = (name: string, argv: readonly string[]): boolean => STEADY_CHECK.test(`${name} ${argv.join(" ")}`);

export const stillFresh = (answer: BaseAnswer | undefined, now: number = Date.now()): answer is BaseAnswer =>
  !!answer && now - answer.at < (answer.steady ? STEADY_TTL_MS : answer.red ? RED_TTL_MS : GREEN_TTL_MS);

/** Answers kept before this was part of the key hold Build's shortened tail in place of the output: they are asked again. */
const FORMAT = "whole-output";

/** One question put to a base: the commit, the image the checks run in, the check's name and command, and the test files it was narrowed to (none: the whole check). */
export function baseAnswerKey(q: { commit: string; image?: string; name: string; command: string; files: readonly string[] }): string {
  return [q.commit, q.image ?? "", q.name, q.command, q.files.length > 0 ? "files" : "whole", [...q.files].sort().join(","), FORMAT].join("\0");
}
