// The runners beyond the JavaScript package managers: how each one's command is narrowed to some test files, and how its output names the files
// that failed. One rule per runner. A rule answers null whenever it is not sure: a wrong narrowing is worse than none, and the whole check runs.
const COLOUR = /\u001b\[[0-9;]*m/g;

/** A command line a rule may read: an optional `cd 'dir' && `, variables it sets, then words with no shell syntax (no quote, pipe, list, expansion). */
const LINE = /^((?:cd '[^']*' && )?)((?:[A-Za-z_]\w*=[\w./:,+-]+\s+)*)([^'"\\|;&<>`$()*?{}[\]~!#\n]+)$/;
const WORD = /^[\w@./=,:+%^-]+$/;

interface Rule {
  name: string;
  /** The command's words with the files in, or null when the command is not this runner's or cannot be narrowed to them. */
  narrow(words: string[], files: string[]): string[] | null;
}

const startsWith = (words: string[], head: readonly string[]): string[] | null => (head.every((w, i) => words[i] === w) ? words.slice(head.length) : null);
const unique = (items: string[]): string[] => [...new Set(items)];
/** A relative path of plain segments: no option look-alike, no climbing out, no space. */
export const plainPath = (path: string): boolean => /^[\w][\w.-]*(?:\/[\w.-]+)*$/.test(path) && !path.split("/").some((s) => s === "..");

const PYTEST_HEADS: readonly (readonly string[])[] = [["pytest"], ["python", "-m", "pytest"], ["python3", "-m", "pytest"], ["uv", "run", "pytest"], ["poetry", "run", "pytest"]];
/** Options that take the next word as their value. Any other long option with no `=` followed by a word is too ambiguous to place. */
const PYTEST_VALUE = new Set(["-k", "-m", "-n", "-p", "-c", "-o", "-W", "--maxfail", "--deselect", "--ignore", "--ignore-glob", "--durations", "--junitxml", "--rootdir", "--tb", "--capture", "--color", "--basetemp", "--import-mode"]);

const pytest: Rule = {
  name: "pytest",
  narrow(words, files) {
    const head = PYTEST_HEADS.find((h) => startsWith(words, h));
    if (!head || !files.every((f) => /\.py$/.test(f) && plainPath(f))) return null;
    const rest = words.slice(head.length);
    const kept: string[] = [];
    for (let i = 0; i < rest.length; i++) {
      const word = rest[i]!;
      if (word === "--") return null;
      if (!word.startsWith("-")) continue; // a path the line already names: the files replace it, or pytest would run both
      if (PYTEST_VALUE.has(word)) {
        const value = rest[++i];
        if (value === undefined) return null;
        kept.push(word, value);
      } else if (/^--[\w-]+=/.test(word) || /^-[a-zA-Z]$/.test(word)) kept.push(word);
      else if (/^-[a-zA-Z]{2,}$/.test(word) && ![...word.slice(1)].some((c) => "kmnpcoW".includes(c))) kept.push(word);
      else if (/^--[\w-]+$/.test(word) && (rest[i + 1] === undefined || rest[i + 1]!.startsWith("-"))) kept.push(word);
      else return null;
    }
    return [...head, ...kept, ...unique(files)];
  },
};

const GO_VALUE = new Set(["-run", "-skip", "-count", "-timeout", "-parallel", "-p", "-cpu", "-tags"]);
/** A package pattern of the line: `.`, `./...`, `./pkg`, `./pkg/...`. */
const GO_PATTERN = /^\.(?:\/[\w.-]+)*(?:\/\.\.\.)?$/;

const go: Rule = {
  name: "go",
  narrow(words, files) {
    const rest = startsWith(words, ["go", "test"]);
    if (!rest || !files.every((f) => f.endsWith("_test.go"))) return null;
    const kept: string[] = [];
    for (let i = 0; i < rest.length; i++) {
      const word = rest[i]!;
      if (word === "-args" || word === "--") return null;
      if (GO_PATTERN.test(word)) continue;
      if (!/^-{1,2}[A-Za-z][\w.-]*(?:=.*)?$/.test(word)) return null; // a word that is neither a flag nor a package pattern: a flag's value we cannot place
      kept.push(word);
      if (GO_VALUE.has(word)) {
        const value = rest[++i];
        if (value === undefined || value.startsWith("-")) return null;
        kept.push(value);
      }
    }
    const dirs: string[] = [];
    for (const file of files) {
      const parts = file.replace(/^\.\//, "").split("/").slice(0, -1);
      if (!parts.every((s) => /^[\w.-]+$/.test(s) && s !== "." && s !== "..")) return null;
      // An import path (what the output names) goes as it is, a repository path gets `./`, which `go test` reads as a directory and not a pattern.
      dirs.push(parts.length === 0 ? "." : /^[\w-]+(?:\.[\w-]+)+$/.test(parts[0]!) ? parts.join("/") : `./${parts.join("/")}`);
    }
    return ["go", "test", ...kept, ...unique(dirs)];
  },
};

const CARGO_TARGET = /^--(?:lib|bins?|examples?|tests?|benches|bench|doc|all-targets|workspace|all|exclude|package|manifest-path)(?:=|$)|^-p$/;

const cargo: Rule = {
  name: "cargo",
  narrow(words, files) {
    const rest = startsWith(words, ["cargo", "test"]);
    if (!rest) return null;
    // `tests/<name>.rs` at the root is the target `<name>`; a unit test in `src/` has no target of its own, and another crate's file needs `-p`.
    const names = files.map((f) => /^tests\/([\w-]+)\.rs$/.exec(f)?.[1]);
    if (names.some((n) => !n)) return null;
    const own = rest.indexOf("--") === -1 ? rest : rest.slice(0, rest.indexOf("--"));
    if (own.some((w) => CARGO_TARGET.test(w))) return null;
    return ["cargo", "test", ...unique(names as string[]).flatMap((n) => ["--test", n]), ...rest];
  },
};

/** One rule per runner; the first that narrows wins. `make` and the commands not listed here are not narrowed. */
export const RUNNER_RULES: readonly Rule[] = [pytest, go, cargo];

// A runner's first words, where a command starts.
const RUN_HEAD = /(?:^|\s)(?=(?:pytest|python3? -m pytest|uv run pytest|poetry run pytest|go test|cargo test)(?:\s|$))/g;
// The setup ends where a command can start: after `&&` or `;`, or after a variable the command sets.
const SETUP_END = /(?:&&|;)\s*$|(?:^|\s)[A-Za-z_]\w*=\S*\s+$/;

/**
 * A line that sets things up with shell syntax (a config file, a secret) and ends with the runner: the setup, kept word for word, and the
 * run. The setup is the check's own, from the repository's settings; only the run is narrowed, and its words are checked as any line's are.
 */
function runAtEnd(line: string): { setup: string; run: string } | null {
  const starts = [...line.matchAll(RUN_HEAD)].map((m) => m.index! + (m[0].length > 0 ? 1 : 0)).reverse();
  for (const at of starts) {
    const setup = line.slice(0, at);
    const run = line.slice(at);
    if (setup === "" || SETUP_END.test(setup)) return { setup, run };
  }
  return null;
}

/** A check's command narrowed to `files` by the runner it starts, in the form it came in (argv, or one `sh -c` line); null when no rule can. */
export function narrowedByRunner(argv: string[], files: string[]): string[] | null {
  let words = argv;
  let wrap = (w: string[]): string[] => w;
  if (argv[0] === "sh" && argv[1] === "-c" && argv.length === 3) {
    const line = LINE.exec(argv[2]!);
    if (line) {
      words = line[3]!.trim().split(/\s+/);
      wrap = (w) => ["sh", "-c", `${line[1]}${line[2]}${w.join(" ")}`];
    } else {
      const split = runAtEnd(argv[2]!);
      if (!split) return null;
      words = split.run.trim().split(/\s+/);
      wrap = (w) => ["sh", "-c", `${split.setup}${w.join(" ")}`];
    }
  }
  if (!words.every((w) => WORD.test(w))) return null;
  for (const rule of RUNNER_RULES) {
    const narrowed = rule.narrow(words, files);
    if (narrowed) return wrap(narrowed);
  }
  return null;
}

const PYTEST_FAILED = /^(?:FAILED|ERROR)\s+([\w./-]+\.py)(?:::|\s|$)/;
const GO_TEST_LINE = /^\s+([\w.-]+_test\.go):\d+/;
const GO_PACKAGE = /^(?:ok|FAIL|\?)\s+(\S+)\s+(?:[\d.]+s\b|\(cached\)|\[)/;
const CARGO_RUNNING = /^\s*Running\s+(\S+)/;
const CARGO_TARGET_FILE = /^tests\/[\w-]+\.rs$/;

/**
 * The failing test files the output of pytest, go and cargo names, once each. Go prints the file without its directory, so the file is put under
 * the import path of the package whose `FAIL` line follows it, and only a dotted import path (a host) is taken: for another module name the
 * path is not told from a directory. Cargo's integration test targets are named by their `Running tests/<name>.rs` line.
 */
export function failingFilesOfRunners(text: string): string[] {
  const found: string[] = [];
  let goFiles: string[] = [];
  let target: string | null = null;
  for (const line of text.replace(COLOUR, "").split("\n")) {
    const py = PYTEST_FAILED.exec(line)?.[1];
    if (py) found.push(py);
    const goFile = GO_TEST_LINE.exec(line)?.[1];
    if (goFile) goFiles.push(goFile);
    const pkg = GO_PACKAGE.exec(line);
    if (pkg) {
      if (line.startsWith("FAIL") && /^[\w-]+(?:\.[\w-]+)+\/[\w./-]*$/.test(pkg[1]!) && !/\[/.test(line)) for (const f of unique(goFiles)) found.push(`${pkg[1]}/${f}`);
      goFiles = [];
    }
    const running = CARGO_RUNNING.exec(line);
    if (running) target = CARGO_TARGET_FILE.test(running[1]!) ? running[1]! : null;
    else if (/^\s*Doc-tests\b/.test(line)) target = null;
    else if (/^test result: FAILED\b/.test(line) && target) found.push(target);
  }
  return unique(found);
}
