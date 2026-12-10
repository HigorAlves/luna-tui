// The shell parser the guards and the scan share: a command string as pipelines of simple commands, with the quoting
// removed. One parser means the hard policy (guards.ts) and the scan (scan.ts) read quotes, nested `sh -c` and `eval` the same way.

// ---------------------------------------------------------------------------------------
// Command parsing. A quote-aware scanner rather than a regex split: the attribution check
// reads the commit message, and a message split on an inner `;` would hide its tail.
// ---------------------------------------------------------------------------------------

/** One simple command, as whitespace-split tokens with the shell quoting removed. */
export type SimpleCommand = string[];
/** The simple commands joined by `|` in one pipeline. */
export type Pipeline = SimpleCommand[];

/** Splits a command string into pipelines (`&&`, `||`, `;`, `&`, newline) and each pipeline
 *  into its simple commands (`|`, `|&`), honouring quotes and backslashes. Subshell and group
 *  punctuation (`(`, `)`, `$(`, backticks, `{`, `}`) is treated as whitespace so a guarded
 *  command wrapped in one is still seen. */
export function parseCommand(command: string): Pipeline[] {
  const pipelines: Pipeline[] = [];
  let pipeline: Pipeline = [];
  let tokens: string[] = [];
  let token = "";
  let inToken = false;
  let quote: '"' | "'" | null = null;

  const endToken = (): void => {
    if (inToken) tokens.push(token);
    token = "";
    inToken = false;
  };
  const endCommand = (): void => {
    endToken();
    if (tokens.length > 0) pipeline.push(tokens);
    tokens = [];
  };
  const endPipeline = (): void => {
    endCommand();
    if (pipeline.length > 0) pipelines.push(pipeline);
    pipeline = [];
  };

  for (let i = 0; i < command.length; i++) {
    const c = command[i] as string;
    const next = command[i + 1];
    const prev = command[i - 1];
    if (quote !== null) {
      if (c === quote) {
        quote = null;
      } else if (c === "\\" && quote === '"' && next !== undefined) {
        token += next;
        i++;
      } else {
        token += c;
      }
      continue;
    }
    if (c === "'" || c === '"') {
      quote = c;
      inToken = true;
    } else if (c === "\\" && next !== undefined) {
      token += next;
      inToken = true;
      i++;
    } else if ((c === "&" && next === "&") || (c === "|" && next === "|")) {
      i++;
      endPipeline();
    } else if (c === "|") {
      if (next === "&") i++;
      endCommand();
    } else if (c === "&" && (prev === ">" || prev === "<" || next === ">")) {
      // `2>&1`, `&>file`: part of a redirection, not a background separator.
      token += c;
      inToken = true;
    } else if (c === ";" || c === "\n" || c === "&") {
      endPipeline();
    } else if (c === "$" && next === "(") {
      i++;
      endToken();
    } else if (c === "(" || c === ")" || c === "`" || c === "{" || c === "}") {
      endToken();
    } else if (/\s/.test(c)) {
      endToken();
    } else {
      token += c;
      inToken = true;
    }
  }
  endPipeline();
  return pipelines;
}

const WRAPPERS = new Set(["sudo", "doas", "env", "command", "exec", "nohup", "time", "builtin"]);
const WRAPPER_FLAGS_WITH_ARG = new Set(["-u", "-g"]);

/** Drops leading env assignments (`FOO=1`) and wrappers (`sudo`, `env`, `exec`, ...) so
 *  the real command is the first token. */
export function unwrap(tokens: SimpleCommand): SimpleCommand {
  let i = 0;
  while (i < tokens.length) {
    const t = tokens[i] as string;
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(t)) {
      i++;
    } else if (WRAPPERS.has(t)) {
      i++;
      while (i < tokens.length && (tokens[i] as string).startsWith("-")) {
        i += WRAPPER_FLAGS_WITH_ARG.has(tokens[i] as string) ? 2 : 1;
      }
    } else {
      break;
    }
  }
  return tokens.slice(i);
}

export function basename(token: string | undefined): string {
  return (token ?? "").replace(/^.*\//, "");
}


export const DOWNLOADERS = new Set(["curl", "wget"]);
export const GUARD_INTERPRETERS = new Set(["sh", "bash", "zsh", "dash", "ksh", "fish", "node", "python", "python3", "perl", "ruby"]);
export const SHELLS = new Set(["sh", "bash", "zsh", "dash", "ksh"]);

/** Every simple command's tokens, quotes removed. */
export const simpleCommands = (command: string): SimpleCommand[] => parseCommand(command).flat();

/** The string a nested shell (`sh -c "..."`) or `eval` runs, or undefined when the command runs none. */
export function nestedScript(tokens: SimpleCommand): string | undefined {
  const unwrapped = unwrap(tokens);
  const cmd = basename(unwrapped[0]);
  if (cmd === "eval") return unwrapped.slice(1).join(" ");
  if (!SHELLS.has(cmd)) return undefined;
  const at = unwrapped.findIndex((a) => /^-[a-zA-Z]*c[a-zA-Z]*$/.test(a));
  return at === -1 ? undefined : unwrapped[at + 1];
}
