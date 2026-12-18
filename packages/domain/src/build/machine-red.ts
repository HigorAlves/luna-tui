// What the machine reads off its own run of the tagged tests: the runner's lines around a scenario's failing frame, whether the scenario's test passed,
// and the language and runner of its file. The writer's report of a red is its own words; these are the runner's. Pure.
import { failingLines } from "./red-site.ts";
import { scenarioTestRange } from "../planning/test-excerpt.ts";

const ANSI = /\u001b\[[0-9;]*[A-Za-z]/g;
const LINES_BEFORE = 25;
const LINES_AFTER = 8;
const CAP_CHARS = 6_000;

/** The runner's lines around the first frame that is inside the scenario's test (pytest prints the assertion above its frame, vitest below), and the frame's place in them. Null when no frame is in range. */
function redCut(output: string, file: string, source: string, id: string): { lines: string[]; frame: number } | null {
  const range = scenarioTestRange(source, id);
  if (!range) return null;
  const inside = failingLines(output, file).find((n) => n >= range.start && n <= range.end);
  if (inside === undefined) return null;
  const lines = output.replace(ANSI, "").split("\n");
  const base = file.split("/").at(-1)!;
  const at = lines.findIndex((l) => l.includes(base) && new RegExp(`${base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}:${inside}(?!\\d)`).test(l));
  if (at === -1) return null;
  const from = Math.max(0, at - LINES_BEFORE);
  return { lines: lines.slice(from, at + LINES_AFTER + 1), frame: at - from };
}

/** The runner's lines around the first frame that is inside the scenario's test. Null when no frame is in range. */
export function machineRedLines(output: string, file: string, source: string, id: string): string | null {
  return redCut(output, file, source, id)?.lines.join("\n").slice(0, CAP_CHARS) ?? null;
}

/** A line that names an error: pytest's `E   …`, or a vitest or jest `…Error: …` line. */
const ERROR_LINE = /^(?:E\s{2,}(\S.*)|\s*((?:[A-Za-z]+)?Error\b.*))$/;

/**
 * The error line nearest the frame that every scenario's cut lines share, when two or more scenarios are in the run. The same error in all of them points at the
 * run (a missing table, a missing setup file), not at the tests. Null when it is not sure: one scenario, a scenario with no lines, or two errors.
 */
export function commonModeFailure(runText: string, scenarios: ReadonlyArray<{ id: string; file: string; source: string }>): string | null {
  if (scenarios.length < 2) return null;
  const firsts = new Set<string>();
  for (const s of scenarios) {
    const cut = redCut(runText, s.file, s.source, s.id);
    if (!cut) return null;
    // pytest prints its `E` lines above the frame, the nearest one last; vitest prints its error below.
    const found = cut.lines.map((l) => ERROR_LINE.exec(l));
    const match = found.slice(0, cut.frame + 1).filter((m) => m).at(-1) ?? found.slice(cut.frame + 1).find((m) => m);
    const text = (match?.[1] ?? match?.[2])?.trim();
    if (!text) return null;
    firsts.add(text);
  }
  return firsts.size === 1 ? [...firsts][0]! : null;
}

const FAILURE_TOKEN = /\b(?:FAIL|FAILED|ERROR|ERRORS|Error|failed|errors?)\b|✗|×|✕|✖|\bAssertionError\b/;
const PASS_SUMMARY = /\b\d+ passed\b|Tests\s+\d+ passed/i;

/** The name of the scenario's test: the first `def test_x` or `it("x"` / `test("x"` of its range. */
function testName(source: string, id: string): string | null {
  const range = scenarioTestRange(source, id);
  if (!range) return null;
  for (const line of source.split("\n").slice(range.start - 1, range.end)) {
    const py = /\bdef\s+(test_\w+)/.exec(line);
    if (py) return py[1]!;
    const js = /\b(?:it|test)(?:\.\w+)*\(\s*(["'`])(.+?)\1/.exec(line);
    if (js) return js[2]!;
  }
  return null;
}

/** True only when the run clearly shows the scenario's test passing: its own PASSED / ✓ line, or a run with no failure anywhere that names the file and says how many passed. */
export function testPassedInRun(output: string, file: string, source: string, id: string): boolean {
  const text = output.replace(ANSI, "");
  const range = scenarioTestRange(source, id);
  if (!range || failingLines(text, file).some((n) => n >= range.start && n <= range.end)) return false;
  const name = testName(source, id);
  const lines = text.split("\n");
  if (name && lines.some((l) => (/\bPASSED\b/.test(l) && l.includes(file) && l.includes(name)) || (l.includes("✓") && l.includes(name)))) return true;
  const base = file.split("/").at(-1)!;
  return !FAILURE_TOKEN.test(text) && PASS_SUMMARY.test(text) && text.includes(base);
}

/** The test file's language and runner, from its extension and the repo's own commands; a field is left out when it is not sure. */
export function testFacts(file: string, commands: readonly string[] = []): { language?: string; runner?: string } {
  const has = (re: RegExp) => commands.some((c) => re.test(c));
  if (/\.py$/.test(file)) return { language: "python", runner: "pytest" };
  if (/\.go$/.test(file)) return { language: "go", runner: "go test" };
  if (/\.rs$/.test(file)) return { language: "rust", runner: "cargo test" };
  const language = /\.(?:ts|tsx|mts|cts)$/.test(file) ? "typescript" : /\.(?:js|jsx|mjs|cjs)$/.test(file) ? "javascript" : undefined;
  if (!language) return {};
  const runner = has(/\bvitest\b/) ? "vitest" : has(/\bjest\b/) ? "jest" : undefined;
  return { language, ...(runner ? { runner } : {}) };
}
