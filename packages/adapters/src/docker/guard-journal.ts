// The stage guard's journal (RFC 0012): SafeAgents writes one JSON line per call it judged into a folder the guard shares with the machine.
// The guard ran beside a stage that read hostile text, and its lines carry that text. `arguments` can hold a secret, and `task` is the user's words.
// So the file is untrusted input. The parser reads each line strictly, copies only what a card event needs, and flattens and caps every string.
// The parser skips a line of the wrong shape and counts it. Nothing here throws on a bad file: a bad journal is an empty one with a note.
import { z } from "zod";

import type { GuardEntry, GuardJournal } from "@hardness/application/shared";
import { safe } from "@hardness/domain/shared";
import { readRegularEnds, readRegularHead } from "../fs/bounded.ts";
import { join } from "node:path";
import { STAGE_FILE } from "@hardness/contracts";

/** The most of a journal the machine reads. */
export const JOURNAL_CAP_BYTES = 4 * 1024 * 1024;
const MAX_SIGNALS = 10;

const text = (cap: number) => z.string().transform((value) => safe(value).slice(0, cap));

// zod strips unknown keys by default: `arguments`, `task`, `judge`, `model` and any future field are never copied.
const Line = z.object({
  id: z.number().int(),
  verdict: z.enum(["blocked", "flagged", "suspicious"]),
  tool: text(64),
  signals: z
    .array(z.object({ id: text(80), severity: z.enum(["low", "medium", "high", "critical"]), title: text(120) }))
    .default([])
    .transform((list) => list.slice(0, MAX_SIGNALS)),
  reason: text(200).nullish().transform((value) => value ?? null),
});

/** The entries of a journal's text, by id. `cut` says the text ends mid-file: its last line may be partial and is dropped. */
export function parseGuardJournal(content: string, options: { cut?: boolean } = {}): GuardJournal {
  const lines = content.split("\n");
  // A text that ends in a newline has an empty last piece; a cut one has a partial last line.
  if (options.cut) lines.pop();
  const entries: Omit<GuardEntry, "source">[] = [];
  let skipped = 0;
  for (const raw of lines) {
    if (raw.trim() === "") continue;
    let parsed: unknown;
    try {
      parsed = JSON.parse(raw);
    } catch {
      skipped += 1;
      continue;
    }
    const line = Line.safeParse(parsed);
    if (line.success) entries.push(line.data);
    else skipped += 1;
  }
  entries.sort((a, b) => a.id - b.id);
  return { entries: entries.map((entry) => ({ ...entry, source: "safeagents" as const })), skipped, truncated: options.cut === true };
}

/** The journal at `path`: the first 4 MB of a regular file, never following a link. A missing file is empty; a link or anything not a regular file is refused (empty, one skipped). */
export async function readGuardJournal(path: string): Promise<GuardJournal> {
  try {
    const { text: content, truncated } = await readRegularHead(path, JOURNAL_CAP_BYTES);
    return parseGuardJournal(content, { cut: truncated });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return { entries: [], skipped: 0, truncated: false };
    return { entries: [], skipped: 1, truncated: false };
  }
}

// The factory's own tool-call guard writes `guard.call` events to `/out/events.jsonl` (RFC 0012, Track C). The agent can write to that folder before the run ends,
// so these lines are untrusted too: the same strict shape, the same caps. The machine reads them in order and numbers them from 1.
const CallLine = z.object({
  kind: z.literal("guard.call"),
  payload: z.object({
    tool: text(64),
    verdict: z.enum(["blocked", "flagged", "suspicious"]),
    findings: z
      .array(z.object({ id: text(80), severity: z.enum(["low", "medium", "high", "critical"]), title: text(120) }))
      .default([])
      .transform((list) => list.slice(0, MAX_SIGNALS)),
    judge: z.enum(["allow", "block", "timeout", "declined", "none"]),
    reason: text(200).nullish().transform((value) => value ?? null),
  }),
});

/** The factory's guard calls in an events.jsonl text, numbered in order. Lines of other kinds are not this journal's. `cut` says the text ends mid-file. */
export function parseFactoryGuard(content: string, options: { cut?: boolean } = {}): GuardJournal {
  const lines = content.split("\n");
  if (options.cut) lines.pop();
  const entries: GuardEntry[] = [];
  let skipped = 0;
  for (const raw of lines) {
    // A cheap look first: a long run has thousands of other events.
    if (raw.trim() === "" || !raw.includes("guard.call")) continue;
    let parsed: unknown;
    try {
      parsed = JSON.parse(raw);
    } catch {
      skipped += 1;
      continue;
    }
    if (typeof parsed !== "object" || parsed === null || (parsed as { kind?: unknown }).kind !== "guard.call") continue;
    const line = CallLine.safeParse(parsed);
    if (!line.success) {
      skipped += 1;
      continue;
    }
    const { tool, verdict, findings, judge, reason } = line.data.payload;
    entries.push({ id: entries.length + 1, verdict, tool, signals: findings, reason, source: "factory", judge });
  }
  return { entries, skipped, truncated: options.cut === true };
}

/** The factory's guard calls of a run: the first and the last 4 MB of `events.jsonl` in its out folder, never following a link. A missing file is empty; a link or anything not a regular file is refused (empty, one skipped).
 *  A file of more than 8 MB loses its middle: `truncated` is true then, and a caller that must fail closed holds the run. */
export async function readFactoryGuard(outDir: string): Promise<GuardJournal> {
  try {
    const { head, tail, gap } = await readRegularEnds(join(outDir, STAGE_FILE.events), JOURNAL_CAP_BYTES);
    if (!gap) return parseFactoryGuard(Buffer.concat([head, tail]).toString("utf8"));
    // The head ends mid-line and the tail starts mid-line: each loses its partial line.
    const first = parseFactoryGuard(head.toString("utf8"), { cut: true });
    const tailText = tail.toString("utf8");
    const second = parseFactoryGuard(tailText.slice(tailText.indexOf("\n") + 1));
    const entries = [...first.entries, ...second.entries].map((entry, index) => ({ ...entry, id: index + 1 }));
    return { entries, skipped: first.skipped + second.skipped, truncated: true };
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return { entries: [], skipped: 0, truncated: false };
    return { entries: [], skipped: 1, truncated: false };
  }
}
