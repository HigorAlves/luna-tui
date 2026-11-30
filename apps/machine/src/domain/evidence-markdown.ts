// An Evidence Pack as markdown: a marked section for the PR body and one comment. Pure. What goes in
// is a model's and a container's text on a public page, so it is flattened (no newline in a cell, no
// HTML, no `@mention`, no `#123` reference) and a host path is never printed.
import type { EvidencePack } from "@hardness/contracts";

import { TOKEN_SHAPES } from "../../runner-video/tools/lib/findings.ts";

export const SECTION_START = "<!-- luna-evidence:start -->";
export const SECTION_END = "<!-- luna-evidence:end -->";
export const COMMENT_MARKER = "<!-- luna-evidence-comment -->";

/** GitHub's limit is 65 536 characters; a body keeps some room. */
export const BODY_CAP = 60_000;

/** The token shapes `redact` knows: the shared list, which the frames tool and `screenFindings` use too. */
export const SECRET_SHAPES = TOKEN_SHAPES;

/** Text with every token-shaped string (API keys, GitHub and Slack tokens, AWS key ids, JWTs) replaced by `[redacted]`. */
export function redact(text: string): string {
  return SECRET_SHAPES.reduce((out, shape) => out.replace(shape, "[redacted]"), text);
}

/** Text with nothing GitHub would turn into a link, an image or a closing reference. A bare address is a link on GitHub, and `Closes https://github.com/o/r/issues/12`
 *  closes on merge: the scheme and `www.` are broken, the text stays readable. A link or an image needs its `(` right after the `]`, a reference definition its `:`: a space
 *  there leaves the address readable and nothing to click under another name, and no image for the page to fetch, however the label was written. Keeps line breaks. */
export function breakLinks(text: string): string {
  return text
    .replace(/\bGH-(?=\d)/gi, "GH\u200b-")
    .replace(/\b(https?)(:\/\/)/gi, "$1\u200b$2")
    .replace(/\bwww\./gi, "www\u200b.")
    .replace(/\]([(:])/g, "] $1");
}

/** A line of someone else's text made safe to print: one line, no HTML at all (a tag can fold the rest of the page away), no mention, no issue reference, no bare address that would autolink,
 *  no link or image of its own, no table break. */
export function safe(text: string, table = false): string {
  const flat = breakLinks(
    redact(text)
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/\s+/g, " ")
      .replace(/@(?=[A-Za-z0-9])/g, "@\u200b")
      // `Closes #12` in a PR body closes issue 12 on merge: a model's text never gets that power.
      .replace(/#(?=\d)/g, "#\u200b"),
  ).trim();
  return table ? flat.replace(/\|/g, "\\|") : flat;
}

const isWeb = (url: string): boolean => /^https?:\/\//i.test(url);

function duration(seconds: number): string {
  const total = Math.round(seconds);
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`;
}

function mediaLine(pack: EvidencePack, m: EvidencePack["media"][number]): string {
  const base = isWeb(m.url) ? `[${safe(m.label)}](${m.url})` : `${safe(m.label)} (local copy)`;
  if (m.kind !== "video" || !pack.video) return `- ${base}`;
  const scores = Object.values(pack.video.scores);
  const mean = scores.length ? `${(scores.reduce((a, b) => a + b, 0) / scores.length).toFixed(1)}/10` : null;
  return `- ${base} · ${duration(pack.video.durationS)} · critic: ${pack.video.verdict}${mean ? `, ${mean}` : ""}`;
}

const FINDINGS_SHOWN = 20;
const layerCell = (n: { passed: number; total: number } | null | undefined, empty = "none"): string => (n ? `${n.passed}/${n.total}` : empty);

/** The results by layer on one line; nothing when the pack has none (a pack from before wave 8). */
function resultsLine(results: NonNullable<EvidencePack["results"]>): string {
  const e2e = results.e2e ? `${layerCell(results.e2e)}${results.e2e.verdict ? ` (${safe(results.e2e.verdict)})` : ""}` : "none";
  const cover = results.coverageDelta ? `coverage +${results.coverageDelta.added} added, ${results.coverageDelta.covered} covered` : "coverage none";
  return `**Results** unit ${layerCell(results.unit, "not counted")} · integration ${layerCell(results.integration, "not counted")} · e2e ${e2e} · ${cover}`;
}

/** The change in the implementer's words (each flattened) and its size. */
function changeLine(d: NonNullable<EvidencePack["diffSummary"]>): string | null {
  const words = [d.what, d.why].map((t) => safe(t).replace(/[.\s]+$/, "")).filter((t) => t !== "");
  const size = d.added !== null || d.removed !== null ? `+${d.added ?? 0} −${d.removed ?? 0} in ${d.files.length} file${d.files.length === 1 ? "" : "s"}` : "";
  const text = [...(words.length ? [`${words.join(". ")}.`] : []), ...(size ? [size] : [])].join(" ");
  return text === "" ? null : `**Change** ${text}`;
}

/** Each finding with how it ended: from the detail when the pack has it, else the plain lines. */
function findingLines(pack: EvidencePack): string[] {
  if (pack.findingsDetail && pack.findingsDetail.length > 0) {
    const shown = pack.findingsDetail.slice(0, FINDINGS_SHOWN).map((f) => `- ${safe(f.severity).slice(0, 40)}: ${safe(f.title).slice(0, 300)} (${f.resolution ? safe(f.resolution).slice(0, 40) : "open"})`);
    const hidden = pack.findingsDetail.length - shown.length;
    return [...shown, ...(hidden > 0 ? [`- … ${hidden} more`] : [])];
  }
  return pack.findings.map((f) => `- ${safe(f)}`);
}

export interface SectionOptions {
  maxChars?: number;
}

/** The pack as the section a PR body carries, between its markers. The scenario table gives way first when it is over `maxChars`. */
export function renderEvidenceSection(pack: EvidencePack, options: SectionOptions = {}): string {
  const cap = options.maxChars ?? BODY_CAP;
  const build = (rows: number): string => {
    const shown = pack.scenarios.slice(0, rows);
    const hidden = pack.scenarios.length - shown.length;
    // What a reviewer reads first: how the scenarios were proven, the commit, the risk, what is still open and how to back out. The rest
    // (the scenario table, the fixes after review, the files outside the plan) is folded away: the PRs were walls of "not run" rows.
    const counted = { pass: 0, fail: 0, not_run: 0 } as Record<string, number>;
    for (const sc of pack.scenarios) counted[sc.result] = (counted[sc.result] ?? 0) + 1;
    const proven = pack.scenarios.length
      ? `${pack.scenarios.length} scenario${pack.scenarios.length === 1 ? "" : "s"}: ${[counted.pass ? `${counted.pass} proven by a test` : "", counted.fail ? `${counted.fail} failing` : "", counted.not_run ? `${counted.not_run} judged by Verify` : ""].filter(Boolean).join(", ")}`
      : "no scenarios";
    const open = (pack.findingsDetail ?? []).filter((f) => !f.resolution);
    const folded = [
      ...(pack.results ? [resultsLine(pack.results)] : []),
      ...((pack.diffSummary ? changeLine(pack.diffSummary) : null) ? ["", changeLine(pack.diffSummary!)!] : []),
      ...(shown.length
        ? ["", "| Scenario | Proof | Result |", "|---|---|---|", ...shown.map((sc) => `| ${safe(sc.text, true)} | ${sc.test ? safe(sc.test, true) : "none"} | ${sc.result === "not_run" ? "judged by Verify" : sc.result} |`), ...(hidden > 0 ? [`| … ${hidden} more | | |`] : [])]
        : []),
      ...(pack.findings.length || pack.findingsDetail?.length ? ["", "**Findings**", ...findingLines(pack)] : []),
      ...(pack.fixes?.length ? ["", "**Changes after review**", ...pack.fixes.map((f) => `- \`${f.sha.slice(0, 7)}\` ${safe(f.summary)}`)] : []),
      ...(pack.outOfMap.length ? ["", "**Outside the plan's map**", ...pack.outOfMap.map((o) => `- ${safe(o)}`)] : []),
    ];
    const lines = [
      SECTION_START,
      "## Evidence",
      "",
      `${proven} · **Commit** \`${pack.commitSha.slice(0, 7)}\` · **Risk** ${pack.risk}${pack.revision !== undefined && pack.revision > 1 ? ` · **Revision** ${pack.revision}` : ""}`,
      ...(pack.note ? ["", `> Degraded: ${safe(pack.note)}`] : []),
      ...(open.length ? ["", "**Open findings**", ...open.slice(0, 10).map((f) => `- ${safe(f.severity).slice(0, 40)}: ${safe(f.title).slice(0, 200)}`)] : []),
      "",
      `**Rollback.** ${safe(pack.rollback).slice(0, 300)}`,
      `**How to verify.** ${safe(pack.howToVerify).slice(0, 300)}`,
      ...(pack.media.length ? ["", ...pack.media.map((m) => mediaLine(pack, m))] : []),
      ...(folded.length ? ["", "<details><summary>Details</summary>", "", ...folded, "", "</details>"] : []),
      SECTION_END,
    ];
    return lines.join("\n");
  };
  let rows = pack.scenarios.length;
  let text = build(rows);
  // Table rows first: halve until it fits, then settle by single rows.
  while (text.length > cap && rows > 0) {
    rows = text.length > cap * 1.5 ? Math.floor(rows / 2) : rows - 1;
    text = build(rows);
  }
  if (text.length <= cap) return text;
  // Something other than the table is too big: cut the middle and keep the end marker.
  const tail = `\n… (cut to fit)\n${SECTION_END}`;
  return text.slice(0, cap - tail.length) + tail;
}

/** The body without a previously merged section, and the blank lines it left. */
export function stripSection(body: string): string {
  const start = body.indexOf(SECTION_START);
  if (start === -1) return body;
  const end = body.indexOf(SECTION_END, start);
  if (end === -1) return body;
  const before = body.slice(0, start).replace(/\n+$/, "");
  const after = body.slice(end + SECTION_END.length).replace(/^\n+/, "");
  return before && after ? `${before}\n\n${after}` : `${before}${after}`;
}

/** The body's marked section (both markers included), or null when it has none. */
export function sectionOf(body: string): string | null {
  const start = body.indexOf(SECTION_START);
  const end = start === -1 ? -1 : body.indexOf(SECTION_END, start);
  return start !== -1 && end !== -1 ? body.slice(start, end + SECTION_END.length) : null;
}

/** Replaces the body's marked section with `section`, or appends it. */
export function mergeSection(body: string, section: string): string {
  const start = body.indexOf(SECTION_START);
  const end = start === -1 ? -1 : body.indexOf(SECTION_END, start);
  if (start !== -1 && end !== -1) return body.slice(0, start) + section.replace(/\n+$/, "") + body.slice(end + SECTION_END.length);
  const trimmed = body.replace(/\s+$/, "");
  return trimmed ? `${trimmed}\n\n${section}` : section;
}

/** The comment Ship upserts: the section plus a marker to find it by. */
export function renderEvidenceComment(pack: EvidencePack, options: SectionOptions = {}): string {
  return `${renderEvidenceSection(pack, { maxChars: (options.maxChars ?? BODY_CAP) - COMMENT_MARKER.length - 1 })}\n${COMMENT_MARKER}`;
}
