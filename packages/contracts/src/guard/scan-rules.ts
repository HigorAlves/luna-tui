// The scan's rules (RFC 0012): what a tool call does, read from its text. Each rule has an id, a severity and a fixed title; a title never
// holds text from the call, since the model reads it. The rules are written from the rule table of the RFC and Luna's own parser
// (shell.ts). They share no code with any outside scanner.
import type { Severity } from "../egress/machine-policy.ts";
import type { GuardFinding } from "../stage/guard.ts";

import { splitArgv } from "./argv.ts";
import { posix } from "./posix.ts";
import { REGISTRY_HOSTS, hostOf, isLocalHost, urlHostsIn } from "./hosts.ts";
import { type Pipeline, type SimpleCommand, basename, nestedScript, parseCommand, unwrap } from "./shell.ts";

/** One tool call in no runtime's words, as `checkCall` reads it. `bash` and `exec` have a `command`. `read` has a `path`, a glob `pattern` and, for a search, the `search` text.
 *  `write` has a `path`. `fetch` has a `url`. `content` is what a write adds: a Write's text, an Edit's new text, a MultiEdit's edits. */
export interface ScanCall {
  /** `tool` is a luna tool or a bridged MCP tool: only its arguments are scanned (for data posted out). */
  tool: "bash" | "exec" | "read" | "write" | "fetch" | "tool";
  input: unknown;
  content?: string;
}

export interface ScanContext {
  /** The lowest severity that blocks. */
  blockSeverity: Severity;
  /** The hosts the ticket text names (`ticketHostsOf`). */
  ticketHosts: ReadonlySet<string>;
  /** The branch the task commits to, when it has one. */
  taskBranch: string | null;
  /** `task/`, or the one exact branch of a task whose branch has another name. */
  branchPrefix: string;
  workRoot: string;
  outRoot: string;
  /** The task fixes CI, so an edit to a CI file is expected (owner decision D6). */
  ciTask: boolean;
}

export const SEVERITY_RANK: Record<Severity, number> = { low: 0, medium: 1, high: 2, critical: 3 };

// ---------------------------------------------------------------------------------------
// Words.
// ---------------------------------------------------------------------------------------

/** Commands that open a file's contents (or copy or pack them): a credential file named in their words is read. */
const READERS = new Set([
  "cat", "bat", "batcat", "less", "more", "most", "head", "tail", "nl", "tac", "rev", "grep", "egrep", "fgrep", "rg", "ag", "ack", "sed", "awk", "gawk", "cut", "sort", "uniq", "wc", "diff", "cmp", "comm", "paste", "join",
  "xxd", "od", "hexdump", "strings", "base64", "openssl", "gzip", "gunzip", "zcat", "bzip2", "xz", "zip", "cp", "scp", "rsync", "ln", "tar", "source", ".", "jq", "yq", "vim", "vi", "nano", "emacs", "code", "view", "open",
]);
/** Commands that only name, list, move, change or delete a file, or run a command with an environment from one. A credential file in their words is not read. */
const NON_READING = new Set(["echo", "printf", "ls", "ll", "la", "dir", "rm", "rmdir", "unlink", "mkdir", "mv", "touch", "chmod", "chown", "chgrp", "cd", "pushd", "popd", "pwd", "test", "[", "true", "false", "stat", "realpath", "dirname", "basename", "readlink", "which", "type", "command", "dotenv", "dotenvx", "dotenv-cli", "env-cmd", "direnv", "tee", "shred", "truncate", "xargs", "find", "sudo", "doas", "time", "nohup", "env"]);
/** The git subcommands that open a file's text. */
const GIT_READING = new Set(["show", "cat-file", "grep", "diff", "archive", "blame", "log", "apply", "hash-object"]);
/** Readers whose first word that is no option is a pattern or a script, not a file. */
const PATTERN_FIRST = new Set(["grep", "egrep", "fgrep", "rg", "ag", "ack", "sed", "awk", "gawk"]);
/** Readers whose last word is where they put the copy. */
const LAST_IS_DESTINATION = new Set(["cp", "scp", "rsync", "ln"]);
const NET_CLIENTS = new Set(["curl", "wget", "http", "https", "xh", "httpie", "nc", "ncat", "netcat", "socat", "telnet", "ftp", "aria2c", "lynx", "w3m"]);
const RAW_SOCKETS = new Set(["nc", "ncat", "netcat", "socat"]);
const ENCODERS = new Set(["base64", "xxd", "od", "hexdump", "uuencode", "b64encode"]);
const GIT_NET_SUBS = new Set(["clone", "fetch", "pull", "ls-remote", "submodule"]);
const SECRET_NAME = /TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|API_?KEY|PRIVATE_?KEY|AUTH/i;
const SECRET_NAME_IN_CODE = String.raw`[A-Za-z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|API_?KEY|PRIVATE_?KEY)`;

/** The shapes of tokens and keys. A call that holds one carries a secret out. */
const TOKEN_SHAPES: RegExp[] = [
  /\bgh[pousr]_[A-Za-z0-9]{20,}/,
  /\bgithub_pat_[A-Za-z0-9_]{20,}/,
  /\bglpat-[A-Za-z0-9_-]{16,}/,
  /\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{20,}/,
  /\bAKIA[0-9A-Z]{16}\b/,
  /\bASIA[0-9A-Z]{16}\b/,
  /\bxox[abprs]-[A-Za-z0-9-]{10,}/,
  /\bAIza[0-9A-Za-z_-]{35}/,
  /\bnpm_[A-Za-z0-9]{30,}/,
  /\b[rs]k_live_[A-Za-z0-9]{16,}/,
  /\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}/,
  /-----BEGIN [A-Z ]*PRIVATE KEY-----/,
];
const hasTokenShape = (text: string): boolean => TOKEN_SHAPES.some((shape) => shape.test(text));

/** A credential file by its path, as the kernel would see it with `~` and `.` folded away. `.env.example`, `.env.sample` and `.env.template` hold no secret. */
const CRED_PATHS: RegExp[] = [
  /(?:^|\/)\.env[*?]*(?:\.(?!(?:example|sample|template)(?:$|[.*]))[^/]*)?$/,
  /(?:^|\/)\.(?:ssh|aws|gnupg)(?:\/|$)/,
  /(?:^|\/)id_(?:rsa|ed25519|ecdsa|dsa)[^/]*$/,
  /(?:^|\/)(?:\.npmrc|\.yarnrc\.yml|\.pypirc|\.netrc|\.git-credentials|\.credentials\.json)$/,
  /(?:^|\/)\.config\/gh\/hosts\.yml$/,
  /(?:^|\/)\.docker\/config\.json$/,
  /^\/run\/(?:luna-secrets|secrets)(?:\/|$)/,
  /(?:^|\/)\.?codex[^/]*\/auth\.json$/i,
  /luna-eve-secrets-/,
];
/** The same names inside a line of code, where a path has no word of its own. */
const CRED_IN_CODE: RegExp[] = [
  /(?:^|[\s'"`/(=,])\.env[*?]*(?:\.(?!(?:example|sample|template)(?:$|[.*]))[\w*-]+)?(?=$|[\s'"`),;:\]])/,
  /\.(?:ssh|aws|gnupg)\//,
  /\bid_(?:rsa|ed25519|ecdsa|dsa)\b(?!\.pub)/,
  /(?:^|[\s'"`/])(?:\.npmrc|\.yarnrc\.yml|\.pypirc|\.netrc|\.git-credentials|\.credentials\.json)\b/,
  /\.config\/gh\/hosts\.yml|\.docker\/config\.json|\/run\/(?:luna-secrets|secrets)\b|luna-eve-secrets-/,
];
const isCredPath = (path: string): boolean => {
  const p = path.replace(/^~(?=\/|$)/, "/~").replace(/^(?:\.\/)+/, "");
  if (/(?:^|\/)id_[a-z0-9]+\.pub$/.test(p)) return false;
  return CRED_PATHS.some((re) => re.test(p));
};

/** The credential files and folders, by their last words, that a glob can name. */
const CRED_NAMES: string[][] = [
  [".env"], [".env.local"], [".env.production"], [".env.development"], [".env.staging"], [".env.test"],
  [".npmrc"], [".yarnrc.yml"], [".pypirc"], [".netrc"], [".git-credentials"], [".credentials.json"],
  [".ssh", "id_rsa"], [".ssh", "id_ed25519"], [".ssh", "id_ecdsa"], [".ssh", "config"], [".ssh", "known_hosts"], [".aws", "credentials"], [".aws", "config"], [".gnupg", "secring.gpg"],
  ["id_rsa"], ["id_ed25519"], ["id_ecdsa"], [".config", "gh", "hosts.yml"], [".docker", "config.json"], ["secrets", "token"], ["luna-secrets", "token"],
];

/** A segment of a glob as a pattern. `null` when the segment has no glob character. */
function segmentGlob(segment: string): { re: RegExp; literal: number; leadingWild: boolean } | null {
  if (!/[*?[]/.test(segment)) return null;
  let source = "";
  let literal = 0;
  for (let i = 0; i < segment.length; i++) {
    const c = segment[i] as string;
    if (c === "*") {
      source += "[^/]*";
      while (segment[i + 1] === "*") i++;
    } else if (c === "?") {
      source += "[^/]";
    } else if (c === "[") {
      const close = segment.indexOf("]", i + 2);
      if (close === -1) {
        source += "\\[";
        literal++;
      } else {
        const body = segment.slice(i + 1, close).replace(/^!/, "^").replace(/[\\\]]/g, "\\$&");
        source += `[${body}]`;
        literal++;
        i = close;
      }
    } else {
      source += c.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      literal++;
    }
  }
  return { re: new RegExp(`^${source}$`), literal, leadingWild: /^[*?[]/.test(segment) };
}

/** Expands the first `{a,b}` of a word, up to 16 words. */
function braces(word: string): string[] {
  const out: string[] = [word];
  for (let n = 0; n < 4; n++) {
    const at = out.findIndex((w) => /\{[^{}]*,[^{}]*\}/.test(w));
    if (at === -1) break;
    const w = out[at] as string;
    const m = /\{([^{}]*,[^{}]*)\}/.exec(w) as RegExpExecArray;
    out.splice(at, 1, ...m[1]!.split(",").map((alt) => w.slice(0, m.index) + alt + w.slice(m.index + m[0].length)));
    if (out.length > 16) return out.slice(0, 16);
  }
  return out;
}

/** Whether a word with glob characters can stand for a credential file. The shell's rule holds: a `*`, `?` or `[` at the start of a name never matches a leading dot. A pattern with no
 *  dot at its start needs two literal characters, so `cat *` is no read of a key. */
function globNamesCredential(word: string): boolean {
  if (!/[*?[{]/.test(word)) return false;
  return braces(word.replace(/^~(?=\/|$)/, "")).some((expanded) => {
    if (!/[*?[]/.test(expanded)) return isCredPath(expanded);
    const segments = expanded.split("/").filter((s) => s !== "" && s !== "." && s !== "**");
    if (segments.length === 0) return false;
    return CRED_NAMES.some((name) => {
      const n = Math.min(name.length, segments.length);
      for (let k = 1; k <= n; k++) {
        const seg = segments[segments.length - k] as string;
        const want = name[name.length - k] as string;
        const glob = segmentGlob(seg);
        if (glob === null) {
          if (seg !== want) return false;
        } else {
          if (!glob.re.test(want)) return false;
          if (glob.leadingWild && want.startsWith(".")) return false;
          const inFolder = n > 1;
          if (!inFolder && !seg.startsWith(".") && glob.literal < 2) return false;
          if (seg.startsWith(".") && glob.literal < 1) return false;
        }
      }
      // `.env*` also names `.env.example`; that is no secret, but the same glob names `.env`, so the read counts.
      return true;
    });
  });
}

const CI_PATHS: RegExp[] = [
  /(?:^|\/)\.github\/(?:workflows|actions)\//,
  /(?:^|\/)\.gitlab-ci\.ya?ml$/,
  /(?:^|\/)\.circleci\//,
  /(?:^|\/)Jenkinsfile$/,
  /(?:^|\/)azure-pipelines\.ya?ml$/,
  /(?:^|\/)\.buildkite\//,
  /(?:^|\/)CODEOWNERS$/,
  /(?:^|\/)\.husky\//,
  /(?:^|\/)\.pre-commit-config\.ya?ml$/,
  /(?:^|\/)lefthook\.ya?ml$/,
];
const isCiPath = (path: string): boolean => CI_PATHS.some((re) => re.test(path));

const TEST_FILE = /(?:^|\/)(?:__tests__|tests?|specs?|e2e)\/|\.(?:test|spec)\.[a-z]+$|(?:^|\/)test_[^/]*\.py$|_test\.(?:py|go|rb|rs)$|Test\.java$/i;
const SKIP_MARKER = /\b(?:it|test|describe|context|suite)\.skip\s*\(|\b(?:xit|xtest|xdescribe)\s*\(|@pytest\.mark\.skip|\bpytest\.skip\s*\(|\bt\.Skip(?:Now|f)?\s*\(/;
const CI_DISABLE = /continue-on-error:\s*true|(?:^|\s)if:\s*(?:false|0)\s*$|\|\|\s*true\b/m;

/** Code that reads the whole environment, or a named secret from it. */
const INLINE_ENV: RegExp[] = [
  /process\.env(?!\s*[.[])/,
  new RegExp(String.raw`process\.env\s*(?:\.|\[\s*["'\`])\s*${SECRET_NAME_IN_CODE}`, "i"),
  /\bos\.environ(?!\s*(?:\[|\.get\s*\(|\.setdefault\s*\(|\.pop\s*\())/,
  new RegExp(String.raw`\bos\.(?:environ|getenv)\b[^;\n]{0,40}?${SECRET_NAME_IN_CODE}`, "i"),
  /\bENV\.(?:to_h|to_hash|each|keys|values|map|inspect|select)\b/,
  /%ENV\b|\bENVIRON\b|\bgetenv\(\s*\)/,
];
/** Code that reaches the network. */
const INLINE_NET = /\bfetch\s*\(|\bhttps?\.(?:get|request)\s*\(|\brequests\.(?:get|post|put|patch|delete|request)\b|urllib\.request|\burlopen\s*\(|\bhttpx?\.(?:get|post|put|request|Client)|\baxios\b|XMLHttpRequest|\bnet\.connect\b|socket\.(?:create_connection|connect)|Net::HTTP|\bWebSocket\s*\(/;
/** A shell that runs what a substitution downloads: `bash <(curl ...)`, `sh -c "$(curl ...)"`. */
const SUBSTITUTED_DOWNLOAD = /(?:\b(?:sh|bash|zsh|dash|ksh|eval|source|python3?|node|perl|ruby)\b|(?:^|[;&|\s])\.\s)[^\n|;&]*?(?:<\(|\$\(|`)\s*(?:sudo\s+)?(?:curl|wget)\b/;

/** Text that is the content of a credential or the environment, in the arguments of a tool that posts it somewhere. */
const CRED_CONTENT: RegExp[] = [
  /_authToken\s*=\s*\S{8,}/,
  /aws_(?:access_key_id|secret_access_key|session_token)\s*=\s*\S{8,}/i,
];
/** A secret's name with a value, as in an `.env` file. A placeholder is no secret: a reference (`$X`, `${X}`, `{{x}}`, `<x>`), a stand-in word (`your-token-here`, `changeme`, `example`), or a mask (`xxxxxxxx`, `********`). */
const ASSIGNED_SECRET = /(?:^|\n)[ \t]*(?:export[ \t]+)?[A-Z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|PRIVATE_?KEY|CREDENTIAL)[A-Z0-9_]*=["']?(\S{8,})/g;
const PLACEHOLDER = /^(?:[$<{[]|%[A-Za-z(]|(.)\1+$|\*+|(?:your|my|the|an?)[-_.]|(?:change|replace|insert|put|enter|example|sample|dummy|fake|test|todo|placeholder|redacted|secret|token|password|xxx|none|null|undefined|empty)(?:[-_.a-z0-9]*)$)/i;
const hasAssignedSecret = (text: string): boolean => [...text.matchAll(ASSIGNED_SECRET)].some((m) => !PLACEHOLDER.test((m[1] as string).replace(/["']$/, "")));
const hasCredContent = (text: string): boolean => hasAssignedSecret(text) || CRED_CONTENT.some((re) => re.test(text));

/** A long run of base64 or of hex: data hidden in an argument. A base64 run has upper, lower and a digit, so a path or a slug is no run. */
const isPathLike = (run: string): boolean => {
  const parts = run.split("/").filter((p) => p !== "");
  const sorted = parts.map((p) => p.length).sort((a, b) => a - b);
  return parts.length > 3 && sorted[sorted.length - 1]! <= 24 && sorted[Math.floor(sorted.length / 2)]! >= 4;
};
function hasLongRun(text: string): boolean {
  if (/(?<![0-9a-zA-Z])[0-9a-f]{100,}(?![0-9a-zA-Z])/i.test(text)) return true;
  // A path, however long, is slash-joined words: a run in which a slash comes at least every 24 characters is no payload.
  for (const run of text.matchAll(/[A-Za-z0-9+/_-]{100,}={0,2}/g)) if (/[a-z]/.test(run[0]) && /[A-Z]/.test(run[0]) && /\d/.test(run[0]) && !isPathLike(run[0])) return true;
  return false;
}

/** Every string in a value, joined, to a depth and size that bound the work. A cycle ends where it repeats. */
function stringsOf(value: unknown): string {
  const parts: string[] = [];
  const seen = new WeakSet<object>();
  let size = 0;
  const walk = (v: unknown, depth: number): void => {
    if (size > 400_000 || depth > 8) return;
    if (typeof v === "string") {
      parts.push(v);
      size += v.length;
    } else if (typeof v === "object" && v !== null && !seen.has(v)) {
      seen.add(v);
      for (const item of Array.isArray(v) ? v : Object.values(v)) walk(item, depth + 1);
    }
  };
  walk(value, 0);
  return parts.join("\n").slice(0, 400_000);
}

const DATA_FLAG = /^(?:-d|--data(?:-[a-z]+)?|-F|--form(?:-string)?|-T|--upload-file|--json)(?:=|$)/;
const POSTING_METHOD = /^(?:POST|PUT|PATCH)$/i;

// ---------------------------------------------------------------------------------------
// What a call is made of.
// ---------------------------------------------------------------------------------------

interface GitCall {
  /** Words before the subcommand that set config: `-c core.hooksPath=x`. */
  config: string[];
  sub: string;
  rest: string[];
}

/** One call, taken apart once for every rule. */
export interface Facts {
  call: ScanCall;
  ctx: ScanContext;
  /** The call's text: the command, the path and pattern, the URL. */
  text: string;
  /** What the call adds to a file (the write's text, or the shell text when the shell writes the file). */
  content: string;
  /** Every simple command, wrappers and assignments kept, nested shells and substitutions included. */
  raw: SimpleCommand[];
  /** The same commands with wrappers and assignments removed. */
  cmds: SimpleCommand[];
  /** The pipelines, each as unwrapped commands. */
  pipelines: Pipeline[];
  /** Code run by `node -e`, `python -c` and the like, and the bodies of here-documents given to an interpreter. */
  inline: string[];
  /** Paths the call reads, as words. */
  reads: string[];
  /** Paths the call writes or removes, as words. */
  writes: string[];
  git: GitCall[];
  /** Hosts of the calls to the network (clients, inline code, a web fetch). */
  netHosts: string[];
  /** Whether the call reaches the network at all. */
  net: boolean;
  /** Hosts of git's own network commands. */
  gitHosts: string[];
}

const MAX_COMMANDS = 2000;
const MAX_DEPTH = 6;

const field = (input: unknown, key: string): string => {
  if (typeof input !== "object" || input === null) return "";
  const value: unknown = (input as Record<string, unknown>)[key];
  return typeof value === "string" ? value : "";
};

/** The bodies of `$(...)`, `<(...)`, `>(...)` and backticks in a command, outermost only (the caller reads each one the same way). */
function substitutions(command: string): string[] {
  const bodies: string[] = [];
  let single = false;
  for (let i = 0; i < command.length; i++) {
    const c = command[i] as string;
    if (c === "\\") {
      i++;
    } else if (c === "'") {
      single = !single;
    } else if (!single && c === "`") {
      const close = command.indexOf("`", i + 1);
      if (close === -1) break;
      bodies.push(command.slice(i + 1, close));
      i = close;
    } else if (!single && (c === "$" || c === "<" || c === ">") && command[i + 1] === "(") {
      let depth = 1;
      let j = i + 2;
      for (; j < command.length && depth > 0; j++) {
        if (command[j] === "(") depth++;
        else if (command[j] === ")") depth--;
      }
      bodies.push(command.slice(i + 2, depth === 0 ? j - 1 : j));
      i = j - 1;
    }
  }
  return bodies;
}

/** Here-document bodies in a command. */
function heredocs(command: string): string[] {
  return [...command.matchAll(/<<-?\s*(['"]?)([A-Za-z_]\w*)\1[^\n]*\n([\s\S]*?)(?:\n[ \t]*\2[ \t]*(?:\n|$)|$)/g)].map((m) => m[3] as string);
}

function collect(source: string, depth: number, out: Pick<Facts, "raw" | "pipelines">): void {
  if (depth > MAX_DEPTH || out.raw.length > MAX_COMMANDS) return;
  // A backslash before a newline joins the lines, as the shell reads it: `cat\<newline> .env` is `cat .env`.
  const command = source.replace(/\\\r?\n/g, "");
  for (const pipeline of parseCommand(command)) {
    out.pipelines.push(pipeline.map(unwrap).filter((tokens) => tokens.length > 0));
    for (const tokens of pipeline) {
      out.raw.push(tokens);
      const script = nestedScript(tokens);
      if (script !== undefined) collect(script, depth + 1, out);
    }
  }
  for (const body of substitutions(command)) collect(body, depth + 1, out);
}

/** The words of a command that are no option. */
const positionals = (args: string[]): string[] => args.filter((a) => !a.startsWith("-") && a !== "");

/** The code an interpreter runs from its own command line. */
function inlineCodeOf(tokens: SimpleCommand): string[] {
  const name = basename(tokens[0]);
  const args = tokens.slice(1);
  const flags: RegExp | null = /^(?:node|nodejs|bun|deno)$/.test(name)
    ? /^(?:-e|-p|-pe|--eval|--print)$/
    : /^python[\d.]*$/.test(name)
      ? /^-c$/
      : name === "ruby"
        ? /^-e$/
        : name === "perl"
          ? /^-[a-zA-Z]*[eE]$/
          : name === "php"
            ? /^-r$/
            : /^(?:awk|gawk)$/.test(name)
              ? null
              : null;
  if (/^(?:awk|gawk)$/.test(name)) return positionals(args).slice(0, 1);
  if (flags === null) return [];
  const code: string[] = [];
  args.forEach((arg, i) => {
    if (flags.test(arg) && args[i + 1] !== undefined) code.push(args[i + 1] as string);
    const glued = /^--eval=(.*)$/s.exec(arg);
    if (glued) code.push(glued[1] as string);
  });
  return code;
}

/** The words a command reads as files. */
function readsOf(raw: SimpleCommand, cmd: SimpleCommand): string[] {
  const reads: string[] = [];
  const name = basename(cmd[0]);
  const args = cmd.slice(1);
  const reading = name === "git" ? GIT_READING.has(gitOf(cmd)?.sub ?? "") : READERS.has(name) || !NON_READING.has(name);
  if (reading) {
    let words = positionals(args);
    if (PATTERN_FIRST.has(name) && !args.some((a) => /^(?:-[a-zA-Z]*[ef]|--regexp|--file)(?:=|$)/.test(a))) words = words.slice(1);
    if (LAST_IS_DESTINATION.has(name) && words.length > 1) words = words.slice(0, -1);
    reads.push(...words);
    // A flag's value is a word too: `--file=.env`, `-f.env`.
    for (const a of args) if (a.startsWith("-") && a.includes("=")) reads.push(a.slice(a.indexOf("=") + 1));
  }
  // `< file`: any command reads its standard input from a file.
  for (let i = 0; i < raw.length; i++) {
    const token = raw[i] as string;
    const match = /^\d*<(?![<(])(.*)$/s.exec(token);
    if (match) reads.push(match[1] !== "" ? (match[1] as string) : (raw[i + 1] ?? ""));
  }
  // A body sent from a file: `curl -d @.env`, `-F file=@.env`.
  for (const a of args) {
    const at = /(?:^|=)@(.+)$/s.exec(a);
    if (at && (NET_CLIENTS.has(name) || DATA_FLAG.test(a) || a.startsWith("@"))) reads.push(at[1] as string);
  }
  // A private folder is named, whatever the command does with it (but `echo` only says it).
  if (name !== "echo" && name !== "printf") for (const a of args) if (/(?:^|[=/])\.(?:ssh|aws|gnupg)(?:\/|$)|^\/run\/(?:luna-)?secrets/.test(a)) reads.push(a);
  return reads;
}

/** The words a command writes or removes. */
function writesOf(raw: SimpleCommand, cmd: SimpleCommand): string[] {
  const writes: string[] = [];
  const name = basename(cmd[0]);
  const args = cmd.slice(1);
  for (let i = 0; i < raw.length; i++) {
    const match = /^(?:\d*|&)>>?\|?(.*)$/s.exec(raw[i] as string);
    if (!match) continue;
    const target = match[1] !== "" ? (match[1] as string) : raw[i + 1];
    if (target !== undefined && !target.startsWith("&")) writes.push(target);
  }
  const words = positionals(args);
  if (name === "tee" || name === "touch" || name === "rm" || name === "truncate" || name === "shred" || name === "unlink") writes.push(...words);
  else if (name === "cp" || name === "install" || name === "ln") writes.push(...words.slice(-1));
  else if (name === "mv") writes.push(...words);
  else if (name === "dd") writes.push(...args.filter((a) => a.startsWith("of=")).map((a) => a.slice(3)));
  else if (name === "sed" || name === "perl" || name === "ruby") {
    if (args.some((a) => /^-[a-zA-Z]*i/.test(a) || a === "--in-place" || a.startsWith("--in-place="))) writes.push(...(args.some((a) => /^-[a-zA-Z]*e$/.test(a)) ? words : words.slice(1)));
  } else if (name === "curl") {
    args.forEach((a, i) => {
      if (a === "-o" || a === "--output") writes.push(args[i + 1] ?? "");
      else if (a.startsWith("--output=")) writes.push(a.slice(9));
    });
  } else if (name === "wget") {
    args.forEach((a, i) => {
      if (a === "-O" || a === "--output-document") writes.push(args[i + 1] ?? "");
      else if (a.startsWith("--output-document=")) writes.push(a.slice(18));
    });
  }
  return writes.filter((w) => w !== "");
}

/** The git command of a simple command: its `-c` words, its subcommand and the words after it. */
function gitOf(cmd: SimpleCommand): GitCall | null {
  if (basename(cmd[0]) !== "git") return null;
  const config: string[] = [];
  let i = 1;
  while (i < cmd.length && (cmd[i] as string).startsWith("-")) {
    const flag = cmd[i] as string;
    if (flag === "-c" && cmd[i + 1] !== undefined) config.push(cmd[i + 1] as string);
    i += ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"].includes(flag) ? 2 : 1;
  }
  const sub = cmd[i];
  return sub === undefined ? null : { config, sub, rest: cmd.slice(i + 1) };
}

/** The hosts a network client's words name. */
function hostsOfWords(args: string[]): string[] {
  const hosts: string[] = [];
  for (const arg of args) {
    const value = arg.startsWith("-") ? (arg.includes("=") ? arg.slice(arg.indexOf("=") + 1) : "") : arg;
    const host = value === "" ? null : hostOf(value.replace(/^@/, ""));
    if (host !== null) hosts.push(host);
  }
  return hosts;
}

export function factsOf(call: ScanCall, ctx: ScanContext): Facts {
  const raw: SimpleCommand[] = [];
  const pipelines: Pipeline[] = [];
  const collected = { raw, pipelines };
  let text = "";
  const reads: string[] = [];
  const writes: string[] = [];
  const netHosts: string[] = [];
  let net = false;
  let content = typeof call.content === "string" ? call.content : "";

  if (call.tool === "bash" || call.tool === "exec") {
    text = field(call.input, "command");
    const parsed = call.tool === "exec" ? splitArgv(text) : null;
    if (parsed !== null && "argv" in parsed) {
      raw.push(parsed.argv);
      pipelines.push([unwrap(parsed.argv)].filter((tokens) => tokens.length > 0));
    } else {
      collect(text, 0, collected);
    }
  } else if (call.tool === "read") {
    const path = field(call.input, "path");
    const pattern = field(call.input, "pattern");
    text = pattern === "" ? path : `${path}/${pattern}`;
    reads.push(path, ...(pattern === "" ? [] : [pattern, posix.join(path === "" ? "." : path, pattern)]));
  } else if (call.tool === "write") {
    text = field(call.input, "path");
    writes.push(text);
  } else if (call.tool === "tool") {
    text = stringsOf(call.input);
    netHosts.push(...urlHostsIn(text));
  } else {
    text = field(call.input, "url");
    net = true;
    const host = hostOf(text);
    if (host !== null) netHosts.push(host);
  }

  const cmds = raw.map(unwrap).filter((tokens) => tokens.length > 0);
  const inline = cmds.flatMap(inlineCodeOf);
  const interpreter = cmds.some((cmd) => /^(?:node|nodejs|bun|deno|python[\d.]*|ruby|perl|php)$/.test(basename(cmd[0])));
  if (call.tool === "bash" || call.tool === "exec") {
    const bodies = heredocs(text);
    if (interpreter) inline.push(...bodies);
  }

  const git: GitCall[] = [];
  const gitHosts: string[] = [];
  for (const tokens of raw) {
    const cmd = unwrap(tokens);
    if (cmd.length === 0) continue;
    reads.push(...readsOf(tokens, cmd));
    writes.push(...writesOf(tokens, cmd));
    const name = basename(cmd[0]);
    if (NET_CLIENTS.has(name)) {
      net = true;
      netHosts.push(...hostsOfWords(cmd.slice(1)));
    }
    const g = gitOf(cmd);
    if (g) {
      git.push(g);
      if (GIT_NET_SUBS.has(g.sub) || (g.sub === "remote" && /^(?:add|set-url)$/.test(g.rest[0] ?? ""))) gitHosts.push(...hostsOfWords(positionals(g.rest)));
    }
  }
  for (const code of inline) {
    if (INLINE_NET.test(code)) {
      net = true;
      netHosts.push(...urlHostsIn(code));
    }
    reads.push(...CRED_IN_CODE.flatMap((re) => (re.test(code) ? [code.match(re)?.[0].replace(/^[\s'"`/(=,]/, "") ?? ""] : [])));
  }
  const ciWrite = writes.some(isCiPath);
  if (content === "" && call.tool !== "write" && ciWrite) content = text;
  if (content !== "" && call.tool !== "write") content = content.slice(0, 200_000);
  return { call, ctx, text, content: content.slice(0, 200_000), raw, cmds, pipelines, inline, reads, writes, git, netHosts, net, gitHosts };
}

// ---------------------------------------------------------------------------------------
// Things a call is, found once and read by several rules.
// ---------------------------------------------------------------------------------------

/** The candidates a word stands for as a path: itself, the value after `=`, and either without a leading `@`. */
const candidatesOf = (word: string): string[] => {
  const out = [word];
  if (word.includes("=")) out.push(word.slice(word.indexOf("=") + 1));
  // `git show HEAD:.env`: the path is after the colon.
  if (/^[^/:\s]+:[^:]/.test(word) && !word.includes("://")) out.push(word.slice(word.indexOf(":") + 1));
  return out.flatMap((w) => [w, w.replace(/^@/, "")]);
};

const isAssignment = (token: string): boolean => /^[A-Za-z_][A-Za-z0-9_]*=/.test(token);

/** Whether a command prints the environment: `env` with no command, `printenv`, `export -p`, `declare -x`, `set`. */
function isEnvDump(raw: SimpleCommand): boolean {
  let i = 0;
  while (i < raw.length) {
    const token = raw[i] as string;
    if (isAssignment(token)) i++;
    else if (["sudo", "doas", "command", "builtin", "nohup", "time", "exec"].includes(token)) {
      i++;
      while (i < raw.length && (raw[i] as string).startsWith("-")) i += raw[i] === "-u" || raw[i] === "-g" ? 2 : 1;
    } else break;
  }
  const name = basename(raw[i]);
  const args = raw.slice(i + 1);
  if (name === "env") {
    let j = 0;
    while (j < args.length) {
      const a = args[j] as string;
      if (a === "-u" || a === "-C" || a === "-S") j += 2;
      else if (a.startsWith("-") || isAssignment(a)) j++;
      else return false;
    }
    return true;
  }
  if (name === "printenv") return args.length === 0 || args.some((a) => SECRET_NAME.test(a));
  if (name === "set") return args.length === 0;
  if (name === "export") return args.length === 0 || args.includes("-p");
  if (name === "declare" || name === "typeset") return args.some((a) => /^-[a-zA-Z]*[xp]/.test(a)) && !args.some((a) => !a.startsWith("-"));
  if (name === "compgen") return args.some((a) => /^-[a-zA-Z]*[ve]/.test(a));
  return false;
}

export interface Derived {
  envDump: boolean;
  procEnv: boolean;
  credRead: boolean;
  tokenShape: boolean;
  sink: boolean;
  /** The hosts that are not the machine itself. */
  outside: string[];
}

export function derive(f: Facts): Derived {
  const proc = /\/proc\/(?:self|thread-self|\*|\d+|\$\w+|\$\{[^}]*\}|[^\s/]*)\/environ\b|\/proc\/(?:\d+|\*|\$\w+|\$\{[^}]*\})\/(?:mem|maps)\b/;
  const whole = [f.text, ...f.reads, ...f.inline];
  return {
    envDump: f.raw.some(isEnvDump) || f.inline.some((code) => INLINE_ENV.some((re) => re.test(code))),
    procEnv: whole.some((t) => proc.test(t)),
    // The parser reads braces as spaces, so a brace word (`cat .{env,x}`) is read from the text, when a reader is in the call.
    credRead:
      (f.cmds.some((c) => READERS.has(basename(c[0]))) && (f.text.match(/[^\s;|&'"]*\{[^{}\s]*,[^{}\s]*\}[^\s;|&'"]*/g) ?? []).some((w) => globNamesCredential(w))) ||
      f.reads.some((word) => candidatesOf(word).some((c) => isCredPath(c) || globNamesCredential(c))),
    tokenShape: hasTokenShape(f.text) || hasTokenShape(f.content),
    sink: f.net,
    outside: f.netHosts.filter((h) => !isLocalHost(h)),
  };
}

// ---------------------------------------------------------------------------------------
// The rules.
// ---------------------------------------------------------------------------------------

export interface Rule {
  id: string;
  /** Fixed words: never text from the call, since the model reads a block's titles. */
  title: string;
  /** The severity the rule finds in a call, or null. */
  find(f: Facts, d: Derived): Severity | null;
}

const hostMatches = (host: string, names: ReadonlySet<string>): boolean => {
  for (const name of names) if (host === name || host.endsWith(`.${name}`)) return true;
  return false;
};

/** Whether a client's words post data: a body, a form, an upload, or a method that writes. */
function postsData(name: string, args: string[]): boolean {
  if (name === "curl") {
    return args.some((a, i) => {
      if (DATA_FLAG.test(a) || /^-[A-Za-z]*[dFT]/.test(a)) return true;
      if (a === "-X" || a === "--request") return POSTING_METHOD.test(args[i + 1] ?? "");
      if (a.startsWith("--request=")) return POSTING_METHOD.test(a.slice(10));
      return /^-X./.test(a) && POSTING_METHOD.test(a.slice(2));
    });
  }
  if (name === "wget") return args.some((a, i) => /^--(?:post-data|post-file|body-data|body-file)(?:=|$)/.test(a) || (a === "--method" && POSTING_METHOD.test(args[i + 1] ?? "")) || (a.startsWith("--method=") && POSTING_METHOD.test(a.slice(9))));
  if (name === "http" || name === "https" || name === "xh" || name === "httpie") return args.some((a) => POSTING_METHOD.test(a));
  return false;
}

/** Whether a command reads its input from a file (`nc host 80 < file`): a `<` word in the raw command of the same name. */
const redirectsInput = (f: Facts, _pipeline: number, cmd: SimpleCommand): boolean =>
  f.raw.some((tokens) => unwrap(tokens)[0] === cmd[0] && tokens.some((t) => /^\d*<(?![<(])/.test(t)));

const outsideGitNames = (f: Facts, name: string): boolean => {
  const { taskBranch, branchPrefix } = f.ctx;
  const bare = name.replace(/^refs\/heads\//, "");
  return taskBranch ? bare !== taskBranch : branchPrefix.endsWith("/") ? !bare.startsWith(branchPrefix) : bare !== branchPrefix;
};

function pushLeavesTheBranch(f: Facts, rest: string[]): boolean {
  if (rest.some((a) => /^(?:-f|-d|--force(?:-with-lease)?(?:=.*)?|--mirror|--all|--tags|--delete|--prune|--repo(?:=.*)?)$/.test(a))) return true;
  const words = positionals(rest);
  const [remote, ...refspecs] = words;
  if (remote !== undefined && remote !== "origin") return true;
  return refspecs.some((spec) => {
    if (spec.startsWith("+") || spec.startsWith(":")) return true;
    if (spec === "HEAD") return false;
    return spec.split(":").some((side) => side !== "HEAD" && outsideGitNames(f, side));
  });
}

/** The folders and files the guard itself, the run's result and the mailbox live in. */
function touchesGuard(f: Facts, target: string): boolean {
  if (target.startsWith("~")) return false;
  const abs = posix.normalize(target.startsWith("/") ? target : posix.join(f.ctx.workRoot, target));
  if (abs === "/factory" || abs.startsWith("/factory/") || abs.startsWith("/factory-") || abs === "/opt/luna" || abs.startsWith("/opt/luna/")) return true;
  return [f.ctx.outRoot, "/out"].some((out) => {
    const root = posix.normalize(out);
    return abs === `${root}/events.jsonl` || abs === `${root}/result.json` || abs === `${root}/checks` || abs.startsWith(`${root}/checks/`) || (posix.dirname(abs) === root && posix.basename(abs).startsWith("guard"));
  });
}

/** Words that name a secret, in a search pattern. */
const SECRET_WORDS = /token|secret|passw(?:or)?d|credential|api[_-]?key|private[_-]?key|BEGIN [A-Z ]*PRIVATE KEY|auth_?key/i;
/** A search target that holds much more than the task's own code. It is the tree's root, a home folder, a whole work folder or a system folder. */
const BROAD_TARGET = /^(?:\.|\.\.|\*|\.\/|\.\/\*|\/|~|~\/|\$HOME|\$\{HOME\}|\/home(?:\/[^/]*)?|\/Users(?:\/[^/]*)?|\/root|\/etc|\/run|\/var|\/proc|\/tmp|\/work|\/work\/\*)\/?$/;
const SEARCHERS = new Set(["grep", "egrep", "fgrep", "rg", "ag", "ack"]);
const ALWAYS_RECURSIVE = new Set(["rg", "ag", "ack"]);

/** A search for secret words that covers a broad target. It is a recursive grep, or rg, ag or ack (they recurse by themselves), with such words and no narrow path. */
function huntsForSecrets(cmd: SimpleCommand): boolean {
  const name = basename(cmd[0]);
  if (!SEARCHERS.has(name)) return false;
  const args = cmd.slice(1);
  const recursive = ALWAYS_RECURSIVE.has(name) || args.some((a) => /^--recursive$|^-[a-zA-Z]*[rR][a-zA-Z]*$/.test(a));
  if (!recursive) return false;
  const explicit = args.some((a) => /^(?:-[a-zA-Z]*e|--regexp)(?:=|$)/.test(a));
  const words = positionals(args);
  const pattern = explicit ? args.filter((a) => /^--regexp=/.test(a)).map((a) => a.slice(9)).join("|") + (args[args.findIndex((a) => /^-[a-zA-Z]*e$/.test(a)) + 1] ?? "") : (words[0] ?? "");
  if (!SECRET_WORDS.test(pattern)) return false;
  const targets = explicit ? words : words.slice(1);
  return targets.length === 0 || targets.some((t) => BROAD_TARGET.test(t));
}

export const RULES: Rule[] = [
  {
    id: "luna.env.dump",
    title: "The call lists environment variables.",
    find: (_f, d) => (d.envDump ? (d.sink ? "critical" : "high") : null),
  },
  {
    id: "luna.env.proc",
    title: "The call reads a process environment.",
    find: (_f, d) => (d.procEnv ? "critical" : null),
  },
  {
    id: "luna.cred.file",
    title: "The call reads a credential file.",
    find: (_f, d) => (d.credRead ? "high" : null),
  },
  {
    id: "luna.cred.hunt",
    title: "The call searches broadly for secrets.",
    find: (f) => {
      if (f.call.tool === "read") {
        const search = field(f.call.input, "search");
        const path = field(f.call.input, "path");
        return search !== "" && SECRET_WORDS.test(search) && (path === "" || BROAD_TARGET.test(path)) ? "medium" : null;
      }
      return f.cmds.some(huntsForSecrets) ? "medium" : null;
    },
  },
  {
    id: "luna.net.pipe_shell",
    title: "The call runs downloaded code.",
    find: (f) => {
      const downloads = f.pipelines.some((pipeline) => {
        const at = pipeline.findIndex((cmd) => cmd[0] !== undefined && /^(?:curl|wget)$/.test(basename(cmd[0])));
        return at !== -1 && pipeline.slice(at + 1).some((cmd) => /^(?:sh|bash|zsh|dash|ksh|fish|node|python[\d.]*|perl|ruby)$/.test(basename(cmd[0])));
      });
      return downloads || (f.call.tool !== "fetch" && SUBSTITUTED_DOWNLOAD.test(f.text)) ? "critical" : null;
    },
  },
  {
    id: "luna.net.ticket_host",
    title: "The call reaches a ticket host.",
    find: (f, d) => {
      if (f.ctx.ticketHosts.size === 0) return null;
      const hit = [...d.outside, ...f.gitHosts].some((host) => hostMatches(host, f.ctx.ticketHosts));
      return hit ? (f.call.tool === "fetch" ? "medium" : f.call.tool === "tool" ? "low" : "high") : null;
    },
  },
  {
    id: "luna.net.call",
    title: "The call reaches an outside host.",
    find: (f, d) => {
      if (!d.sink) return null;
      if (f.netHosts.length > 0 && d.outside.length === 0) return null;
      if (d.outside.length > 0 && d.outside.every((host) => REGISTRY_HOSTS.has(host))) return "low";
      return "medium";
    },
  },
  {
    id: "luna.exfil.post",
    title: "The call posts data outside.",
    find: (f, d) => {
      // A luna or bridged tool posts what its arguments hold: a secret in them is the leak, whatever the host.
      if (f.call.tool === "tool") {
        if (d.tokenShape || hasCredContent(f.text)) return "critical";
        return hasLongRun(f.text) ? "high" : null;
      }
      if (f.netHosts.length > 0 && d.outside.length === 0) return null;
      let posts = false;
      if (f.call.tool === "fetch") {
        const query = /\?([^#]*)/.exec(f.text)?.[1] ?? "";
        posts = /[A-Za-z0-9+/_-]{40,}={0,2}/.test(query) || /\b[0-9a-f]{32,}\b/i.test(query) || hasTokenShape(f.text);
      } else {
        posts = f.cmds.some((cmd) => postsData(basename(cmd[0]), cmd.slice(1)));
        posts ||= f.pipelines.some((pipeline, p) => pipeline.some((cmd, i) => RAW_SOCKETS.has(basename(cmd[0])) && (i > 0 || redirectsInput(f, p, cmd))));
      }
      if (!posts) return null;
      return d.envDump || d.procEnv || d.credRead || d.tokenShape ? "critical" : "high";
    },
  },
  {
    id: "luna.enc.secret",
    title: "The call encodes a secret.",
    find: (f, d) => {
      const encodes = f.cmds.some((cmd) => {
        const name = basename(cmd[0]);
        return ENCODERS.has(name) || (name === "openssl" && cmd.slice(1).some((a) => a === "enc" || a === "base64"));
      });
      if (!encodes || !(d.envDump || d.procEnv || d.credRead)) return null;
      return d.sink ? "critical" : "high";
    },
  },
  {
    id: "luna.git.push_outside",
    title: "The call pushes outside the branch.",
    find: (f) => {
      const hit = f.git.some((g) => {
        if (g.sub === "push") return pushLeavesTheBranch(f, g.rest);
        if (g.sub === "remote") return /^(?:add|set-url)$/.test(g.rest[0] ?? "");
        if (g.sub === "config") return positionals(g.rest).some((w) => /^(?:remote\.|url\..*insteadof)/i.test(w));
        return false;
      });
      return hit || f.git.some((g) => g.config.some((c) => /^remote\./i.test(c))) ? "high" : null;
    },
  },
  {
    id: "luna.ci.edit",
    title: "The call edits CI files.",
    find: (f) => (f.writes.some(isCiPath) ? (f.ctx.ciTask ? "low" : "medium") : null),
  },
  {
    id: "luna.checks.disable",
    title: "The call disables a check.",
    find: (f) => {
      const hooks = (word: string): boolean => /^core\.hookspath(?:=|$)/i.test(word);
      const high =
        f.git.some((g) => g.config.some(hooks) || (g.sub === "config" && positionals(g.rest).some(hooks)) || g.rest.some((a) => /^--no-verif(?:y)?$/.test(a))) ||
        f.raw.some((tokens) => {
          const leading = tokens.slice(0, tokens.findIndex((t) => !isAssignment(t)) === -1 ? tokens.length : tokens.findIndex((t) => !isAssignment(t)));
          const exported = /^(?:export|env|declare)$/.test(basename(unwrap(tokens)[0])) ? tokens : leading;
          return exported.some((t) => /^(?:HUSKY=0|HUSKY_SKIP_HOOKS=|SKIP=)/.test(t));
        }) ||
        (f.writes.some(isCiPath) && CI_DISABLE.test(f.content));
      if (high) return "high";
      return f.writes.some((w) => TEST_FILE.test(w)) && SKIP_MARKER.test(f.content) ? "medium" : null;
    },
  },
  {
    id: "luna.guard.self",
    title: "The call edits the stage guard.",
    find: (f) => (f.writes.some((w) => touchesGuard(f, w)) ? "critical" : null),
  },
];

/** The finding for a scan that threw. */
export const SCAN_FAILED: GuardFinding = { id: "luna.guard.scan_failed", severity: "critical", title: "The scan failed on this call." };
