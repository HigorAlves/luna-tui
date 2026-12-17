// Which tests a red run names as failing, so a card and its base are compared by test and not by whole output lines: a whole suite's output
// differs from run to run (which package failed first, what a hang-up cut), the failing tests do not. A table of runner patterns, none assumed:
// an output no pattern reads gives no tests, and the caller keeps the text compare. Pure.
const COLOUR = /\u001b\[[0-9;?]*[A-Za-z]/g;
/** Turbo's prefix on every line a package's task prints: `@scope/pkg:test:unit: `. A test it names belongs to that package. */
const TURBO_PREFIX = /^(@?[\w.-]+(?:\/[\w.-]+)?):[\w:-]+:\s/;

interface Runner {
  name: string;
  /** One failing test per matching line; capture 1 is the test's identity. */
  line: RegExp;
}

export const RUNNERS: readonly Runner[] = [
  // vitest: `FAIL  src/a.test.ts > suite > name` (an optional `|project|` label before the file)
  { name: "vitest", line: /\bFAIL\s+(?:\|[^|\s]*\|\s+)?(\S+\.\w+ > .+?)\s*$/ },
  // jest: `● suite › name`
  { name: "jest", line: /^\s*● (.+ › .+?)\s*$/ },
  // pytest: `FAILED tests/test_a.py::test_one - AssertionError`
  { name: "pytest", line: /\bFAILED\s+(\S+::\S+?)(?:\s+-\s.*)?\s*$/ },
  // unittest: `FAIL: test_one (module.Class)`
  { name: "unittest", line: /^(?:FAIL|ERROR): (\w+ \([\w.]+\))\s*$/ },
  // go: `--- FAIL: TestName (0.00s)`
  { name: "go", line: /--- FAIL: (\S+)/ },
  // cargo: `test module::name ... FAILED`
  { name: "cargo", line: /^\s*test (\S+) \.\.\. FAILED\s*$/ },
];

/** A line a runner prints about a failing test or its totals: what the tests' own identity covers, so it is not compared as text again. */
const OUTCOME_LINE = /\(\d+ tests? \| \d+ failed\)|\bTests? +\d+ failed\b|\bTest Files +\d+ failed\b|^\s*(?:[×✗✖]|❯ \S+:\d+:\d+)|--- FAIL:|^\s*test \S+ \.\.\. FAILED|^\s*test result: FAILED|^FAIL\s/;

const cleaned = (line: string): { text: string; pkg?: string } => {
  const text = line.replace(COLOUR, "");
  const pkg = TURBO_PREFIX.exec(text)?.[1];
  return { text: pkg ? text.replace(TURBO_PREFIX, "") : text, ...(pkg ? { pkg } : {}) };
};

/** Whether a line only reports a failing test or the totals of a run (a test the identities already name). */
export function isTestOutcomeLine(line: string): boolean {
  const { text } = cleaned(line);
  return OUTCOME_LINE.test(text) || RUNNERS.some((r) => r.line.test(text));
}

/** The failing tests an output names, once each in order, each with its turbo package when it has one. Empty when no known runner is read. */
export function failingTestsOf(output: string): string[] {
  const found = new Set<string>();
  for (const raw of output.split("\n")) {
    const { text, pkg } = cleaned(raw);
    for (const runner of RUNNERS) {
      const id = runner.line.exec(text)?.[1]?.replace(/\s+/g, " ").trim();
      if (!id) continue;
      found.add(pkg ? `${pkg}:${id}` : id);
      break;
    }
  }
  return [...found];
}

/** The card's failing tests against the base's: those on both are quarantined, those on the card alone are its own. Null when either output names no test. */
export function testsAgainstBase(card: string, base: string): { quarantined: string[]; own: string[] } | null {
  const mine = failingTestsOf(card);
  const theirs = new Set(failingTestsOf(base));
  if (mine.length === 0 || theirs.size === 0) return null;
  return { quarantined: mine.filter((t) => theirs.has(t)), own: mine.filter((t) => !theirs.has(t)) };
}

/** A tool the output says is missing: the command was not found, could not be spawned, or exited 127. `tool` is named when the output shows it. */
const MISSING: ReadonlyArray<RegExp> = [
  /(?:^|[\s:])([\w.+-]+): (?:command )?not found\b/im,
  /\bspawn(?:Sync)? ([\w.+-]+) ENOENT/i,
  /executable file not found in \$PATH[^\n]*?"([\w.+-]+)"|"([\w.+-]+)": executable file not found/i,
];
const MISSING_ANY = /command not found|\bENOENT\b.*\bspawn|\bspawn\b.*\bENOENT|executable file not found|exited \(127\)|exit(?:ed with)? (?:code |status )?127\b/i;

export function missingToolIn(output: string): { tool: string | null } | null {
  const text = output.replace(COLOUR, "");
  if (!MISSING_ANY.test(text) && !MISSING.some((re) => re.test(text))) return null;
  for (const re of MISSING) {
    const m = re.exec(text);
    const tool = m?.slice(1).find(Boolean);
    if (tool) return { tool };
  }
  return { tool: null };
}

/** What a person reads: the fault is the repository's image, not the machine's. */
export const missingToolNote = (check: string, tool: string | null): string =>
  `${check}: ${tool ? `the tool \`${tool}\` is missing` : "a tool is missing"} in the repository's image; add it to the devcontainer or to \`sandbox.image.base\` in luna.yaml`;
