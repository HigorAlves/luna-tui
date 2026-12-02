// Slack's mrkdwn as runs: the text of a message in order, each piece with its style, link or mention, so a client shows it formatted without
// reading mrkdwn. The plain text stays beside it. One pass over the text, bounded in pieces; a mark that closes nothing is text. Pure.
import type { SlackRun } from "@hardness/contracts";

import type { NameResolver } from "../adapters/slack/mrkdwn.ts";

type Style = NonNullable<SlackRun["style"]>[number];

/** The most runs one message answers; past it the rest is one plain run. */
export const MAX_RUNS = 500;
/** A style's two marks are at most this far apart. */
const SPAN = 1_000;
const DEPTH = 4;
const MARKS: Record<string, Style> = { "*": "bold", _: "italic", "~": "strike" };
const BEFORE = /[\s([{"'“‘.,;:!?/—-]/;
const AFTER = /[\s)\]}"'”’.,;:!?/—-]/;
const FENCE = "```";

const unescape = (text: string): string => text.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");

/** `<…>` as a run; null for something that is none. */
function entity(body: string, resolve: NameResolver): Omit<SlackRun, "style"> | null {
  const bar = body.indexOf("|");
  const [target, label] = bar < 0 ? [body, ""] : [body.slice(0, bar), body.slice(bar + 1)];
  const name = unescape(label);
  if (/^@[A-Z0-9]+$/.test(target)) return { text: `@${name || resolve(target.slice(1)) || target.slice(1)}`, user: target.slice(1) };
  if (/^#[A-Z0-9]+$/.test(target)) return { text: `#${name || target.slice(1)}`, channel: target.slice(1) };
  if (/^!subteam\^[A-Z0-9]+$/.test(target)) return { text: name ? (name.startsWith("@") ? name : `@${name}`) : `@${target.slice(9)}`, usergroup: target.slice(9) };
  if (target === "!here" || target === "!channel" || target === "!everyone") return { text: `@${target.slice(1)}`, broadcast: target.slice(1) as "here" };
  if (/^!date\^\d+\^/.test(target)) return { text: name };
  if (/^(?:https?:\/\/|mailto:)[^\s<>]+$/.test(target)) return { text: name || unescape(target), link: unescape(target) };
  return null;
}

export function slackRuns(text: string, resolve: NameResolver = () => undefined): SlackRun[] {
  const out: SlackRun[] = [];
  const push = (run: Omit<SlackRun, "style">, style: Style[]): void => {
    if (run.text === "") return;
    const last = out.at(-1);
    const plain = Object.keys(run).length === 1;
    const same = last && JSON.stringify(last.style ?? []) === JSON.stringify(style) && Object.keys(last).every((k) => k === "text" || k === "style");
    if (plain && same) last.text += run.text;
    // Past the bound what is left has no formatting of its own.
    else if (out.length >= MAX_RUNS && last) last.text += run.text;
    else if (out.length === MAX_RUNS - 1) out.push({ text: run.text });
    else out.push({ ...run, ...(style.length > 0 ? { style } : {}) });
  };

  const inline = (from: string, style: Style[], depth: number): void => {
    let plain = "";
    const flush = (): void => {
      push({ text: unescape(plain) }, style);
      plain = "";
    };
    for (let i = 0; i < from.length; ) {
      const c = from[i]!;
      if (c === "`") {
        const end = from.indexOf("`", i + 1);
        if (end > i + 1 && end - i <= SPAN) {
          flush();
          push({ text: unescape(from.slice(i + 1, end)) }, [...style, "code"]);
          i = end + 1;
          continue;
        }
      } else if (c === "<") {
        const end = from.indexOf(">", i + 1);
        const run = end > 0 && end - i <= 4_000 ? entity(from.slice(i + 1, end), resolve) : null;
        if (run) {
          flush();
          push(run, style);
          i = end + 1;
          continue;
        }
      } else if (c in MARKS && depth < DEPTH && (i === 0 || BEFORE.test(from[i - 1]!))) {
        const end = closing(from, i, c);
        if (end > 0) {
          flush();
          inline(from.slice(i + 1, end), [...style, MARKS[c]!], depth + 1);
          i = end + 1;
          continue;
        }
      }
      plain += c;
      i++;
    }
    flush();
  };

  /** Lines outside a fence: a quoted one carries its style, its line break too. */
  const lines = (from: string): void => {
    const parts = from.split("\n");
    parts.forEach((line, i) => {
      const quoted = line.startsWith("&gt;");
      const style: Style[] = quoted ? ["quote"] : [];
      inline(quoted ? line.slice(4).replace(/^ /, "") : line, style, 0);
      if (i < parts.length - 1) push({ text: "\n" }, style);
    });
  };

  let rest = text;
  for (let open = rest.indexOf(FENCE); open >= 0; open = rest.indexOf(FENCE)) {
    const end = rest.indexOf(FENCE, open + 3);
    if (end < 0) break;
    lines(rest.slice(0, open));
    push({ text: unescape(rest.slice(open + 3, end).replace(/^\n/, "")) }, ["pre"]);
    rest = rest.slice(end + 3).replace(/^\n/, "");
  }
  lines(rest);
  return out;
}

/** Where the mark at `open` closes: on the same line, with text inside and a word's end after it; -1 when it does not. */
function closing(text: string, open: number, mark: string): number {
  const first = text[open + 1];
  if (first === undefined || /\s/.test(first) || first === mark) return -1;
  const limit = Math.min(text.length, open + SPAN);
  for (let i = open + 2; i < limit; i++) {
    if (text[i] === "\n") return -1;
    if (text[i] === mark && !/\s/.test(text[i - 1]!) && (i + 1 === text.length || AFTER.test(text[i + 1]!) || text[i + 1]! in MARKS)) return i;
  }
  return -1;
}
