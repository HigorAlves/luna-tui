// A case's repo.json (how its repository is built on its fixture), the file refs a case names (`golden:` and `case:`), and the placeholders
// its stage.json, expect.json and golden answers may hold: `${commit:<name>}`, `${short:<name>}`, `${diff:<a>..<b>}`. Pure but for
// `resolveFileRef`, which reads the file system to refuse a link that leaves its folder.
import { existsSync, realpathSync } from "node:fs";
import { join, resolve, sep } from "node:path";
import { z } from "zod";

/** Names the runner gives itself: a repo.json commit may not take one. */
export const RESERVED_COMMITS = ["seed", "start", "tip", "worktree"] as const;
const CommitName = z
  .string()
  .regex(/^[a-z][a-z0-9-]*$/, "a commit name is lower-case letters, digits and dashes")
  .refine((n) => !(RESERVED_COMMITS as readonly string[]).includes(n), "seed, start, tip and worktree are the runner's own names");

/** `golden:<path under the fixture's .golden>` or `case:<path under the case folder>`. */
export const FileRefString = z
  .string()
  .regex(/^(golden|case):[^/\\].*$/, "golden:<path> or case:<path>")
  .refine((ref) => !ref.split(/[\\/:]/).includes(".."), "no .. in a file ref");

export const RepoSpec = z.object({
  schema: z.literal(1),
  /** Patches under the fixture's `.golden/` (`patches/bug.patch`), applied into the seed commit. */
  seed: z.array(z.string().min(1).refine((p) => !p.startsWith("/") && !p.split(/[\\/]/).includes(".."), "a path under .golden")).default([]),
  /** Commits on top of the seed, in order; the last is `start`, where the agent begins. Each name is usable as `${commit:<name>}` and as a check's ref. */
  commits: z
    .array(
      z.object({
        name: CommitName,
        message: z.string().min(1),
        /** A patch applied with `git apply`. */
        patch: FileRefString.optional(),
        /** Repo path to the file written there. */
        files: z.record(z.string().min(1), FileRefString).optional(),
        /** Repo paths deleted. */
        remove: z.array(z.string().min(1)).optional(),
      }),
    )
    .default([]),
});
export type RepoSpec = z.infer<typeof RepoSpec>;

/** The commit names a case may use before the run: `seed`, `start` and its own. */
export const caseCommitNames = (spec: RepoSpec | undefined): string[] => ["seed", "start", ...(spec?.commits.map((c) => c.name) ?? [])];

/** Where a file ref points, refusing one whose real path leaves its folder (a link out of it) or does not exist. */
export function resolveFileRef(ref: string, where: { caseDir: string; fixtureDir: string }): string {
  const parsed = FileRefString.safeParse(ref);
  if (!parsed.success) throw new Error(`${ref}: ${parsed.error.issues[0]!.message}`);
  const at = ref.indexOf(":");
  const kind = ref.slice(0, at);
  const base = kind === "golden" ? join(where.fixtureDir, ".golden") : where.caseDir;
  const path = resolve(base, ref.slice(at + 1));
  if (!existsSync(path)) throw new Error(`${ref}: no such file (${path})`);
  const real = realpathSync(path);
  const realBase = realpathSync(base);
  if (real !== realBase && !real.startsWith(`${realBase}${sep}`)) throw new Error(`${ref}: its real path leaves ${kind === "golden" ? "the fixture's .golden" : "the case folder"}`);
  // A case's golden legs are the self-test's alone: never a file of the repo, a grader's overlay or a patch.
  if (kind === "case" && (real === realBase || real === join(realBase, "golden") || real.startsWith(`${join(realBase, "golden")}${sep}`))) throw new Error(`${ref}: a case's golden/ folder is never a file ref`);
  return real;
}

const PLACEHOLDER = /\$\{(commit|short|diff):([^}]*)\}/g;
const DUMMY_SHA = "0".repeat(40);

export interface Placeholders {
  commits: Set<string>;
  diffs: Array<{ from: string; to: string }>;
}

function walk(value: unknown, onString: (text: string) => string): unknown {
  if (typeof value === "string") return onString(value);
  if (Array.isArray(value)) return value.map((v) => walk(v, onString));
  if (value !== null && typeof value === "object") return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, walk(v, onString)]));
  return value;
}

/** Every placeholder in a JSON value's strings: the commit names and the diff ranges. A malformed one throws. */
export function placeholdersIn(value: unknown): Placeholders {
  const found: Placeholders = { commits: new Set(), diffs: [] };
  walk(value, (text) => {
    for (const [, kind, arg] of text.matchAll(PLACEHOLDER)) {
      if (kind === "diff") {
        const m = /^([a-z][a-z0-9-]*)\.\.([a-z][a-z0-9-]*)$/.exec(arg!);
        if (!m) throw new Error(`\${diff:${arg}}: write \${diff:<a>..<b>} with two commit names`);
        found.commits.add(m[1]!).add(m[2]!);
        if (!found.diffs.some((d) => d.from === m[1] && d.to === m[2])) found.diffs.push({ from: m[1]!, to: m[2]! });
      } else {
        if (!/^[a-z][a-z0-9-]*$/.test(arg!)) throw new Error(`\${${kind}:${arg}}: a commit name is lower-case letters, digits and dashes`);
        found.commits.add(arg!);
      }
    }
    return text;
  });
  return found;
}

/** The value with each placeholder replaced: a commit by its sha (or the first 7 characters), a diff by its text. An unknown name throws. */
export function substitute(value: unknown, known: { commits: Record<string, string>; diffs?: Record<string, string> }): unknown {
  return walk(value, (text) =>
    text.replace(PLACEHOLDER, (_all, kind: string, arg: string) => {
      if (kind === "diff") {
        const diff = known.diffs?.[arg];
        if (diff === undefined) throw new Error(`\${diff:${arg}}: no such diff was read`);
        return diff;
      }
      const sha = known.commits[arg];
      if (!sha) throw new Error(`\${${kind}:${arg}}: no commit named ${arg}`);
      return kind === "short" ? sha.slice(0, 7) : sha;
    }),
  );
}

/** The value with every placeholder replaced by a dummy that passes a schema (a sha of zeros, an empty diff), for the load-time parse. */
export function withDummies(value: unknown): unknown {
  return walk(value, (text) => text.replace(PLACEHOLDER, (_all, kind: string) => (kind === "diff" ? "" : kind === "short" ? DUMMY_SHA.slice(0, 7) : DUMMY_SHA)));
}
