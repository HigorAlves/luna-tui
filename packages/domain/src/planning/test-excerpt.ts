// What the red_check judge reads of a scenario's test: the test's own source, cut around its tag. The test is the writer's text, so it
// reaches the judge as data (apps/factory/src/core/render/decide.ts quotes the whole check). Pure.
export const EXCERPT_LINES = 300;
export const EXCERPT_CHARS = 16_000;

const escape = (text: string): string => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/** The tagged test's place in `source`: the index of its tag line and the index after its last line, or null when nothing carries the tag. */
function locate(lines: string[], id: string): { at: number; end: number } | null {
  const tag = new RegExp(`@scenario:${escape(id)}(?![A-Za-z0-9_-])`);
  const anyTag = /@scenario:/;
  const at = lines.findIndex((line) => tag.test(line));
  if (at === -1) return null;
  let end = Math.min(lines.length, at + EXCERPT_LINES);
  for (let i = at + 1; i < end; i++) {
    // The next scenario's tag ends this one, but a tag in a comment above its test is one line early: keep the lines up to it.
    if (anyTag.test(lines[i]!) && !tag.test(lines[i]!)) {
      end = i;
      break;
    }
  }
  return { at, end };
}

/** The lines of `source` from the one tagged `@scenario:<id>` (the tag on its own, never `S1` inside `S10`) down to the next tag, at most 300 lines and 16,000 characters; the head of the file when nothing carries the tag. */
export function testExcerpt(source: string, id: string): string {
  const lines = source.split("\n");
  const found = locate(lines, id);
  if (!found) return source.slice(0, EXCERPT_CHARS);
  return lines.slice(found.at, found.end).join("\n").slice(0, EXCERPT_CHARS);
}

/** The 1-based file lines of the test tagged `@scenario:<id>`: from its tag to the line before the next tag (or the file end). Null when nothing carries the tag. */
export function scenarioTestRange(source: string, id: string): { start: number; end: number } | null {
  const found = locate(source.split("\n"), id);
  return found ? { start: found.at + 1, end: found.end } : null;
}

/** The same excerpt as `testExcerpt`, each line prefixed with its file line number; the `mark` line starts with `>`. Null when nothing carries the tag. */
export function numberedExcerpt(source: string, id: string, mark?: number): string | null {
  const lines = source.split("\n");
  const found = locate(lines, id);
  if (!found) return null;
  return lines
    .slice(found.at, found.end)
    .map((line, i) => `${found.at + i + 1 === mark ? ">" : " "} ${found.at + i + 1} | ${line}`)
    .join("\n")
    .slice(0, EXCERPT_CHARS);
}
