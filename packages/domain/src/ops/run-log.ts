// A run's log as lines (RFC 0015): what a container wrote, cut into lines whatever pieces it came in, with
// the time docker stamped apart from the text, redacted whole before anything is cut. Pure.
// Not covered, as for every redaction here: a value printed reversed, split or compressed.
import { redact as redactShapes } from "@domain/shared/sanitize/redact.ts";
import { secretRedactor } from "@domain/shared/redact-secrets.ts";

/** The longest text one line is answered with. */
export const LINE_CAP = 64 * 1024;
/** The most of one line that is held while it is read. */
const HELD_CAP = 1024 * 1024;
/** More than any form of a value: what is dropped from the end of a line cut while it was read, where half a value may be. */
const CUT_MARGIN = 16 * 1024;
/** Docker reads a container's output in pieces of this size, and stamps each. */
const DOCKER_PIECE = 16 * 1024;
const STAMP = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{9}Z) /;
const STAMPS = /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{9}Z /g;
/** A piece of a value shorter than this is not hunted for: it would mangle ordinary text. */
const MIN_PIECE = 8;

export interface LogLine {
  /** The line's number in its log, from 1. */
  n: number;
  /** When it was written; null for a log kept before lines had a time. */
  at: string | null;
  text: string;
}

/** Cuts a stream of bytes into lines. Bytes are held, not text, so a character or a value in two chunks stays whole. */
export class LineSplitter {
  private held: Buffer[] = [];
  private size = 0;
  private over = false;

  constructor(private readonly cap = HELD_CAP) {}

  push(chunk: Buffer): string[] {
    const lines: string[] = [];
    let start = 0;
    for (let end = chunk.indexOf(10); end >= 0; end = chunk.indexOf(10, start)) {
      this.hold(chunk.subarray(start, end));
      lines.push(this.take());
      start = end + 1;
    }
    if (start < chunk.length) this.hold(Buffer.from(chunk.subarray(start)));
    return lines;
  }

  /** What came after the last newline. */
  rest(): string {
    return this.take();
  }

  private hold(piece: Buffer): void {
    const room = this.cap - this.size;
    if (piece.length > room) this.over = true;
    const kept = piece.subarray(0, Math.max(0, room));
    this.held.push(kept);
    this.size += kept.length;
  }

  private take(): string {
    let text = Buffer.concat(this.held).toString("utf8").replace(/\r$/, "");
    if (this.over) text = text.slice(0, Math.max(0, text.length - CUT_MARGIN));
    this.held = [];
    this.size = 0;
    this.over = false;
    return text;
  }
}

/** A line of `docker logs --timestamps`; null for one docker did not stamp. A line longer than docker's piece carries a stamp at each: they are taken out. */
export function parseStamped(line: string): { at: string; text: string } | null {
  const stamp = STAMP.exec(line);
  if (!stamp) return null;
  const text = line.slice(stamp[0].length);
  return { at: stamp[1]!, text: Buffer.byteLength(text) >= DOCKER_PIECE ? text.replace(STAMPS, "") : text };
}

/** Replaces the values of every set, each line of a value of several, and the token shapes nobody named. */
export function logRedactor(sets: ReadonlyArray<Readonly<Record<string, string>>>): (text: string) => string {
  const each = sets.map((set) => secretRedactor(set));
  const pieces = sets.map((set) =>
    Object.entries(set).flatMap(([name, value]) => (value.includes("\n") ? value.split(/\r?\n/).filter((piece) => piece.trim().length >= MIN_PIECE).map((piece) => ({ name, piece: piece.trim() })) : [])),
  ).flat().sort((a, b) => b.piece.length - a.piece.length);
  return (text) => {
    let out = each.reduce((said, redact) => redact(said), text);
    for (const { name, piece } of pieces) if (out.includes(piece)) out = out.split(piece).join(`[secret:${name}]`);
    return redactShapes(out);
  };
}

/** A line's text as it is answered: redacted whole, then cut to the cap. */
export function shown(text: string, redact: (text: string) => string): string {
  const clean = redact(text);
  return clean.length > LINE_CAP ? `${clean.slice(0, LINE_CAP)}… (line cut)` : clean;
}
