// Where a red test fails. A test that fails in its SETUP (an assert before the scenario's last action, on behaviour the plan adds) needs a
// different fix than one that fails on the outcome. This reads the runner's frames and the test's own lines. Pure.
import { scenarioTestRange } from "../planning/test-excerpt.ts";

export type RedSiteKind = "setup" | "outcome" | "action" | "outside" | "unknown";

const ANSI = /\u001b\[[0-9;]*[A-Za-z]/g;
// path:line[:col] in a pytest, vitest, jest, go or rust frame.
const FRAME = /([\w./-]+\.[A-Za-z0-9]+):(\d+)(?::\d+)?/g;

/** The distinct line numbers, in order of appearance, that the runner's frames name in `file`. */
export function failingLines(output: string, file: string): number[] {
  const lines: number[] = [];
  for (const match of output.replace(ANSI, "").matchAll(FRAME)) {
    const path = match[1]!.replace(/^\/work\//, "").replace(/^\.\//, "");
    // Go prints the file's base name only.
    const same = path === file || file.endsWith(`/${path}`) || path.endsWith(`/${file}`);
    const line = Number(match[2]);
    if (same && !lines.includes(line)) lines.push(line);
  }
  return lines;
}

const NEUTRAL = /^(?:$|#|\/\/|\/\*|\*|@|(?:async\s+)?def\s|(?:it|test|describe)(?:\.\w+)*\(|func\s+Test|fn\s|[)\]};,\s]+$)/;
const ASSERT = /^(?:await\s+)?(?:assert\b|self\.assert|expect\w*\(|assert\.|assert\w*!|t\.(?:Fatal|Error)|require\.|(?:assert|check)\w*\()/;

function role(line: string): "assert" | "action" | "none" {
  const text = line.trim();
  if (NEUTRAL.test(text)) return "none";
  return ASSERT.test(text) ? "assert" : "action";
}

/** The failing line inside the scenario's test, and what kind of statement it is. `outside`: no frame in the test (a fixture fails); `unknown`: two or more. */
export function redSite(output: string, file: string, source: string, id: string): { line: number | null; kind: RedSiteKind } {
  const range = scenarioTestRange(source, id);
  const inside = range ? failingLines(output, file).filter((n) => n >= range.start && n <= range.end) : [];
  if (inside.length === 0) return { line: null, kind: "outside" };
  if (inside.length > 1) return { line: null, kind: "unknown" };
  const line = inside[0]!;
  const lines = source.split("\n");
  const roles = lines.slice(range!.start - 1, range!.end).map(role);
  const at = line - range!.start;
  if (roles[at] === "none") return { line: null, kind: "unknown" };
  if (roles[at] === "action") return { line, kind: "action" };
  const action = roles.indexOf("action", at + 1);
  // Cleanup after the last assert is an action with no assert behind it: it does not make the failing assert a setup line.
  const setup = action !== -1 && roles.indexOf("assert", action + 1) !== -1;
  return { line, kind: setup ? "setup" : "outcome" };
}

const NOT_A_VALUE = /ImportError|ModuleNotFoundError|NameError|SyntaxError|IndentationError|TypeError|AttributeError|ReferenceError|Cannot find module|fixture '[^']*' not found|ENOENT|No such file or directory/;
const VALUE = /AssertionError|\bassert\b[^\n]*(?:==|!=|\bin\b)|Expected|Received|toEqual|toBe\b|left\s*==\s*right|\bgot\b[^\n]*\bwant\b/;

/** True when the failure is a compared value that differs, false for a typo, an import, a path or a fixture. */
export function isValueMismatch(output: string): boolean {
  const text = output.replace(ANSI, "");
  return !NOT_A_VALUE.test(text) && VALUE.test(text);
}
