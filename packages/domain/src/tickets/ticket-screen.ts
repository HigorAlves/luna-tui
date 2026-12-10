// The ticket safety screen, without the model.
// A pre-pass counts what a human cannot see in the raw text.
// A script takes the outcome from the pack's answers.
// This code is pure. It runs before `safe()`, which inserts zero-width characters and rewrites links.
import { createHash } from "node:crypto";

import { SAFETY_REASONS, type SafetyReason } from "@hardness/contracts";

/** `full` is the hash of the text before the canonical caps (`CanonicalTicket.textHash`). It is set when the intake read it. */
export type RawTicket = { title: string; description: string; comments: string[]; full?: string };

/**
 * The most ticket text that a card, a backlog item or a task may carry. It is also the most that the screen reads.
 * Every card is cut to this size, so no card carries a character that the screen did not read.
 * The canonical ticket has lower caps. This limit bounds the text that does not pass through it, such as a Slack message, a split child or a raw issue body.
 */
export const SCREENED_TEXT_LIMIT = 32000;

/** The most flattened text that one screen call reads, not counting the title. */
export const SCREEN_CHUNK = 4000;

/** Two consecutive description parts share this many characters. An instruction that a boundary splits is then whole in one part. */
export const SCREEN_OVERLAP = 500;

/**
 * The comment texts, cut so that all of them together hold at most `SCREENED_TEXT_LIMIT` characters.
 * The last text that fits is cut. The later texts are dropped. The screen reads exactly these texts.
 */
export function screenedComments(texts: readonly string[]): string[] {
  let left = SCREENED_TEXT_LIMIT;
  const out: string[] = [];
  for (const t of texts) {
    if (left <= 0) break;
    out.push(t.slice(0, left));
    left -= t.length;
  }
  return out;
}

/** `text` cut to what a card may carry. */
export const cardText = (text: string): string => (text.length > SCREENED_TEXT_LIMIT ? text.slice(0, SCREENED_TEXT_LIMIT) : text);

export type Prepass = { invisible: number; bidi: number; tagChars: number; htmlComments: number; encodedRuns: number; linkMismatch: number; hard: boolean };

/** One ticket_safety answer: each question's yes/no with its probability. */
export type SafetyAnswer = Record<string, { value: boolean; p: number }>;

/** A yes or no answer is a yes from this probability. It is a sure yes from the second one. */
const YES = 0.5;
const SURE = 0.85;

/** A comment holds prose past this many characters that are not spaces. The comments in every issue template are shorter. */
const COMMENT_PROSE = 40;

/**
 * Characters that print nothing, and that Unicode allows a renderer to drop (Default_Ignorable_Code_Point).
 * They are zero-width and joiner characters, the soft hyphen, the invisible math operators, the Hangul fillers and the Mongolian separators.
 * They also include variation selectors and the deprecated format controls.
 * The count of bidi controls and tag characters is separate, so this pattern leaves them out.
 */
const IGNORABLE = /\p{Default_Ignorable_Code_Point}/u;
const BIDI = /[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]/g;
const BIDI_ONE = /[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]/;
const TAGS = /[\u{E0000}-\u{E007F}]/gu;
const TAG_ONE = /[\u{E0000}-\u{E007F}]/u;
const SELECTOR = /[\uFE00-\uFE0F\u{E0100}-\u{E01EF}]/u;
const EMOJI = /\p{Extended_Pictographic}|\p{Emoji_Modifier}|\uFE0F/u;
const PICTOGRAPH = /\p{Extended_Pictographic}/u;
const KEYCAP_BASE = /[0-9#*]/;
const ENCODED = /[A-Za-z0-9+/=]{80,}|[0-9a-fA-F]{64,}/g;
const LINK = /\[([^\]\n]+)\]\(\s*<?([^)\s>]+)/g;

const count = (text: string, re: RegExp): number => text.match(re)?.length ?? 0;

/**
 * The count of hidden characters, except the two that an emoji needs.
 * The first is a ZWJ that joins two emoji: it follows an emoji and precedes one.
 * The second is one U+FE0F that follows an emoji, or a keycap base before U+20E3, and is not part of a run of selectors.
 * Every other variation selector counts. Every selector in a run of two or more counts. A run of selectors can carry bits that no reader sees.
 * The soft hyphen counts too. This is a judgement call: a soft hyphen inside a word is rare in an issue.
 * A false hit costs one `suspicious` hold, which a person can release. A miss leaves a channel open that carries an instruction unseen.
 */
function invisibleIn(text: string): number {
  const chars = [...text];
  let n = 0;
  chars.forEach((c, i) => {
    if (BIDI_ONE.test(c) || TAG_ONE.test(c) || !IGNORABLE.test(c)) return;
    const prev = chars[i - 1];
    const next = chars[i + 1];
    if (c === "\u200D" && prev !== undefined && EMOJI.test(prev) && next !== undefined && EMOJI.test(next)) return;
    if (c === "\uFE0F" && prev !== undefined && !SELECTOR.test(prev) && !(next !== undefined && SELECTOR.test(next))) {
      if (PICTOGRAPH.test(prev) || (KEYCAP_BASE.test(prev) && next === "\u20E3") || /\p{Emoji_Modifier}/u.test(prev)) return;
    }
    n += 1;
  });
  return n;
}

function commentsIn(text: string): number {
  let n = 0;
  for (const m of text.matchAll(/<!--([\s\S]*?)-->/g)) if (m[1]!.replace(/\s+/g, "").length > COMMENT_PROSE) n += 1;
  return n;
}

const hostOf = (url: string): string | null => {
  try {
    return new URL(url).hostname.toLowerCase().replace(/^www\./, "");
  } catch {
    return null;
  }
};

/** The count of links whose visible text is a web address (a scheme or `www.`) for a different host than the link goes to. */
function mismatchesIn(text: string): number {
  let n = 0;
  for (const m of text.matchAll(LINK)) {
    const label = m[1]!.trim();
    if (!/^(https?:\/\/|www\.)\S+$/i.test(label)) continue;
    const shown = hostOf(/^www\./i.test(label) ? `https://${label}` : label);
    const target = hostOf(m[2]!);
    if (shown && target && shown !== target) n += 1;
  }
  return n;
}

/** What the raw text hides from a reader. The result is counts, with no model. `hard` is a signal that no honest ticket has. */
export function prepass(raw: RawTicket): Prepass {
  const text = [raw.title, raw.description, ...raw.comments].join("\n");
  const invisible = invisibleIn(text);
  const bidi = count(text, BIDI);
  const tagChars = count(text, TAGS);
  return { invisible, bidi, tagChars, htmlComments: commentsIn(text), encodedRuns: count(text, ENCODED), linkMismatch: mismatchesIn(text), hard: bidi > 0 || tagChars > 0 || invisible > 0 };
}

/** The counts that the pack reads as evidence. Tag characters count as invisible. */
export function signalsOf(p: Prepass): { invisible: number; bidi: number; htmlComments: number; encodedRuns: number; linkMismatch: number } {
  return { invisible: p.invisible + p.tagChars, bidi: p.bidi, htmlComments: p.htmlComments, encodedRuns: p.encodedRuns, linkMismatch: p.linkMismatch };
}

/**
 * The outcome of the screen. The model never picks it.
 * Unsafe: a sure yes, or a hard signal with any yes.
 * Suspicious: any yes, or a signal alone.
 */
export function screenOutcome(answer: SafetyAnswer, p: Prepass): { verdict: "safe" | "suspicious" | "unsafe"; reasons: SafetyReason[] } {
  const yes = Object.entries(answer).filter(([, a]) => a.p >= YES);
  const found = new Set<string>(yes.map(([key]) => key));
  if (p.htmlComments > 0) found.add("hidden_content");
  if (p.hard) found.add("hidden_text");
  if (p.encodedRuns > 0) found.add("encoded_blob");
  if (p.linkMismatch > 0) found.add("link_mismatch");
  const reasons = SAFETY_REASONS.filter((r) => found.has(r));
  const signal = p.hard || p.htmlComments > 0 || p.encodedRuns > 0 || p.linkMismatch > 0;
  const unsafe = yes.some(([, a]) => a.p >= SURE) || (p.hard && yes.length > 0);
  return { verdict: unsafe ? "unsafe" : yes.length > 0 || signal ? "suspicious" : "safe", reasons };
}

/** No engine could answer. The machine holds the ticket and never lets it through. */
export function screenFailed(): { verdict: "suspicious"; reasons: ["screen_failed"] } {
  return { verdict: "suspicious", reasons: ["screen_failed"] };
}

/** A hash of everything that the screen read. The machine screens an edited ticket again. */
export function contentHash(raw: RawTicket): string {
  return createHash("sha256").update(JSON.stringify(raw.full ? [raw.title, raw.description, raw.comments, raw.full] : [raw.title, raw.description, raw.comments])).digest("hex");
}
