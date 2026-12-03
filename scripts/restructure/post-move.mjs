#!/usr/bin/env node
// RFC 0016, phase 2, lane C: every path string the move breaks that is not an import specifier.
//
// Run right AFTER move.mjs (which git-mv's the files per the maps and rewrites import/export specifiers), on the moved tree:
//   node scripts/restructure/post-move.mjs [repoRoot] [--dry]
//
// What it does, in order:
//   1. P(...)   an explicit patch { file, find, replace, why }. `file` is the POST-move path. `find` must match exactly `count` times
//               (default once) or the run fails loudly, listing the patch. When `find` is absent and `replace` is already there the
//               patch counts as applied (the script is idempotent).
//   2. R(...)   "rebase": the tests and sources that read a neighbour through `import.meta` (`new URL("../x", import.meta.url)`,
//               `join(import.meta.dirname, "..", "x")`, `resolve(dirname(fileURLToPath(import.meta.url)), "..", "x")`). Each such
//               expression is recomputed from the file's OLD directory to its NEW one (the maps give both), so a test that drops
//               into `__tests__/` or a package gets the right number of `..`. The number of expressions per file is asserted.
//   3. K(...)   "keys": scan tests name files by their path in the old src tree ("application/slack-send.ts"); they are rewritten to
//               the new key (layer + path inside the package, "application/slack/slack-send.ts").
//   4. A check that every path a rebase or an `exists` list produces exists on disk. A run that cannot find a target fails.
//
// Nothing here edits docs prose (phase 5); docs-paths.md lists those lines.

import { createHash } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, posix, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const DRY = args.includes("--dry");
const ROOT = resolve(args.find((a) => !a.startsWith("--")) ?? join(HERE, "..", ".."));

// ---------------------------------------------------------------------------------------------------------------- the maps

const MAP = ["machine", "contracts", "factory"].flatMap((m) => JSON.parse(readFileSync(join(HERE, `${m}-map.json`), "utf8")));
const TO_OF = new Map(MAP.map((e) => [e.from, e.to]));
const FROM_OF = new Map(MAP.map((e) => [e.to, e.from]));
const newOf = (old) => TO_OF.get(old) ?? old;
/** The old path of a file now at `path` (a file the maps do not know did not move). */
const oldOf = (path) => FROM_OF.get(path) ?? path;

const OLD_SRC = "apps/machine/src/";
/** "application/pipeline.ts" (old, relative to apps/machine/src) -> "application/pipeline/pipeline.ts" (layer + path inside the package). */
function newKey(oldKey) {
  const to = TO_OF.get(OLD_SRC + oldKey);
  if (to === undefined) return null;
  const m = /^packages\/(domain|application|adapters|testing)\/src\/(.*)$/.exec(to);
  if (m) return `${m[1]}/${m[2]}`;
  if (to.startsWith(OLD_SRC)) return to.slice(OLD_SRC.length);
  throw new Error(`newKey: ${oldKey} goes to ${to}, which is not a machine tree`);
}

const dirOf = (path) => posix.dirname(path);
const depth = (path) => dirOf(path).split("/").length;
/** Segments from a file's directory up to the repository root: `"..", ".."`. */
const upSegs = (path) => Array.from({ length: depth(path) }, () => '".."').join(", ");
const q = (s) => JSON.stringify(s);

// ----------------------------------------------------------------------------------------------------------- the machinery

// A rebase is not idempotent by content (the new text is read as an old one), so a ledger remembers what it wrote: a file whose text is the
// one a rebase left is already rebased. A fresh move (new text) is rebased again.
const LEDGER = join(ROOT, "scripts", "restructure", ".post-move-ledger.json");
const ledger = existsSync(LEDGER) ? JSON.parse(readFileSync(LEDGER, "utf8")) : {};
const sha = (t) => createHash("sha1").update(t).digest("hex");
const rebased = new Set();
const files = new Map(); // post-move path -> text (loaded lazily, written at the end)
const read = (file) => {
  if (!files.has(file)) {
    const abs = join(ROOT, file);
    if (!existsSync(abs)) throw new Error(`no such file (post-move path): ${file}`);
    files.set(file, readFileSync(abs, "utf8"));
  }
  return files.get(file);
};
const failures = [];
const stats = {}; // category -> count of applied-or-already-applied patches
const log = [];
const exists = []; // { file, path (repo-relative) }
const touched = new Set();

const occurrences = (text, find) => (find === "" ? 0 : text.split(find).length - 1);
const bump = (cat) => (stats[cat] = (stats[cat] ?? 0) + 1);

/** An explicit patch. `count: null` means "at least once"; `exist` lists repo-relative paths the new text must leave on disk. */
function P(cat, file, find, replace, why, { count = 1, exist = [] } = {}) {
  const removal = replace === "";
  const label = `[${cat}] ${file}: ${why}`;
  let text;
  try {
    text = read(file);
  } catch (e) {
    failures.push(`${label}\n    ${e.message}`);
    return;
  }
  const n = occurrences(text, find);
  const ok = count === null ? n >= 1 : n === count;
  if (ok) {
    files.set(file, text.split(find).join(replace));
    touched.add(file);
    bump(cat);
    log.push(`applied   ${label}`);
  } else if (n === 0 && (removal || text.includes(replace))) {
    bump(cat);
    log.push(`already   ${label}`);
  } else {
    failures.push(`${label}\n    find matched ${n} time(s), wanted ${count === null ? ">= 1" : count}:\n    ${JSON.stringify(find.length > 300 ? `${find.slice(0, 300)}...` : find)}`);
  }
  for (const path of exist) exists.push({ file, path });
}

// ------------------------------------------------------------------------------------------------------------------ rebase

/** Where the old target of a `import.meta` expression is now. A file the maps move goes to its `to`; a directory whose files all moved the
 *  way the file did stays where it is relative to the file (`__golden__/` moves with its test); anything else did not move. */
function newTarget(file, oldDir, oldTarget) {
  const exact = TO_OF.get(oldTarget);
  if (exact !== undefined) return exact;
  const dir = oldTarget.replace(/\/+$/, "");
  const under = MAP.filter((e) => e.from.startsWith(`${dir}/`));
  const newDir = dirOf(file);
  if (under.length > 0 && under.every((e) => posix.relative(newDir, e.to) === posix.relative(oldDir, e.from))) return null; // moves with the file: unchanged
  return oldTarget;
}

const URL_RE = /new URL\((["`])([^"`]*)\1,(\s*)import\.meta\.url\)/g;
const JOIN_RE = /\b(join|resolve)\(\s*(import\.meta\.dirname|dirname\(fileURLToPath\(import\.meta\.url\)\))((?:\s*,\s*"[^"]*")+)(\s*)\)/g;

function relTo(newDir, target) {
  return posix.relative(newDir, target) || ".";
}

/** Rebases every `import.meta`-relative expression of `file`; returns the number it recognised. */
function rebase(file, want, why) {
  const old = oldOf(file);
  const oldDir = dirOf(old);
  const newDir = dirOf(file);
  let text;
  try {
    text = read(file);
  } catch (e) {
    failures.push(`[rebase] ${file}: ${e.message}`);
    return;
  }
  if (ledger[file] === sha(text)) {
    log.push(`already   ${file}: rebased by an earlier run (${why})`);
    stats.rebase = (stats.rebase ?? 0) + 1;
    return;
  }
  let seen = 0;
  const check = (path, template) => {
    const abs = template ? path.slice(0, path.indexOf("${")).replace(/[^/]*$/, "") || "." : path;
    exists.push({ file, path: posix.join(newDir, abs) });
  };
  const fix = (str, isJoin, render) => {
    seen++;
    if (!isJoin && !str.startsWith(".")) return null;
    const oldTarget = posix.join(oldDir, str);
    const target = newTarget(file, oldDir, oldTarget);
    // Already rebased: read from the NEW directory, the text reaches the place it was meant for.
    if (target === null) {
      check(posix.join(...[str]), str.includes("${"));
      return null;
    }
    const asIs = posix.join(newDir, str);
    if (asIs === target || asIs === target.replace(/\/+$/, "")) {
      check(str, str.includes("${"));
      return null;
    }
    const rel = relTo(newDir, target);
    check(rel, str.includes("${"));
    return render(rel, str);
  };
  let next = text.replace(URL_RE, (all, quote, str, sp) => {
    const out = fix(str, null, (rel, s) => {
      const trailing = /(^|\/)\.?\/?$/.test(s) && (s.endsWith("/") || s === "." || s.endsWith("/."));
      let r = rel.startsWith(".") ? rel : `./${rel}`;
      if (trailing && !r.endsWith("/")) r += "/";
      return r;
    });
    return out === null ? all : `new URL(${quote}${out}${quote},${sp}import.meta.url)`;
  });
  next = next.replace(JOIN_RE, (all, fn, base, segs, tail) => {
    const parts = [...segs.matchAll(/"([^"]*)"/g)].map((m) => m[1]);
    const str = parts.join("/");
    const out = fix(str, true, (rel) => rel.split("/").map(q).join(", "));
    if (out === null) return all;
    return `${fn}(${base}, ${out}${tail})`;
  });
  if (seen !== want) {
    failures.push(`[rebase] ${file}: ${why}\n    recognised ${seen} import.meta expression(s), wanted ${want}`);
    return;
  }
  rebased.add(file);
  if (next !== text) {
    files.set(file, next);
    touched.add(file);
    log.push(`rebased   ${file} (${seen} expression(s)): ${why}`);
  } else log.push(`already   ${file} (${seen} expression(s)): ${why}`);
  stats.rebase = (stats.rebase ?? 0) + 1;
}
const R = rebase;

// ------------------------------------------------------------------------------------------------------------------- keys

/** Rewrites every "layer/old/path.ts" string literal of a scan test to its new key. Literals the map does not know are left alone. */
function K(file, why) {
  let text;
  try {
    text = read(file);
  } catch (e) {
    failures.push(`[keys] ${file}: ${e.message}`);
    return;
  }
  let changed = 0;
  const next = text.replace(/"((?:domain|application|adapters|bootstrap)\/[A-Za-z0-9_./-]+\.ts)"/g, (all, key) => {
    const to = newKey(key);
    if (to === null || to === key) return all;
    changed++;
    return `"${to}"`;
  });
  if (changed > 0) {
    files.set(file, next);
    touched.add(file);
    log.push(`keys      ${file} (${changed} literal(s)): ${why}`);
  } else log.push(`keys-none ${file}: ${why}`);
  bump("keys");
}

// ------------------------------------------------------------------------------------------------------------- shared text

/** The scan of the machine's four trees, in a test that read `apps/machine/src` whole. `ups` is the way from the test's folder to the repository root. */
const scanSnippet = (file) => `const REPO = join(import.meta.dirname, ${upSegs(file)});
// RFC 0016: the machine's code is three layer packages and the app, so a scan walks every tree. A file's key is its layer and its path inside the
// package ("application/slack/slack-send.ts", "bootstrap/stages.ts"); tests (and \`__tests__\` folders) are left out.
const SRC_TREES: Array<[layer: string, dir: string]> = [["domain", "packages/domain/src"], ["application", "packages/application/src"], ["adapters", "packages/adapters/src"], ["testing", "packages/testing/src"], ["", "apps/machine/src"]];
function machineSources(): Array<{ file: string; key: string }> {
  const walk = (dir: string): string[] =>
    readdirSync(dir, { withFileTypes: true }).flatMap((entry) =>
      entry.isDirectory() ? (entry.name === "node_modules" || entry.name === "__tests__" ? [] : walk(join(dir, entry.name))) : entry.name.endsWith(".ts") && !entry.name.endsWith(".test.ts") ? [join(dir, entry.name)] : [],
    );
  return SRC_TREES.flatMap(([layer, dir]) => walk(join(REPO, dir)).map((file) => ({ file, key: join(layer, relative(join(REPO, dir), file)) })));
}`;
const SRC_TREE_PATHS = ["packages/domain/src", "packages/application/src", "packages/adapters/src", "packages/testing/src", "apps/machine/src"];

// ===================================================================================================================== patches

// ---- 1. tests that scan the machine's source tree ----------------------------------------------------------------------

{
  const f = "packages/adapters/src/git/__tests__/host-git.test.ts";
  P("scan", f,
    `const SRC = join(import.meta.dirname, "..", "..");

function sources(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return sources(path);
    return path.endsWith(".ts") && !path.endsWith(".test.ts") ? [path] : [];
  });
}`,
    scanSnippet(f), "scans the whole machine src: now the four trees", { exist: SRC_TREE_PATHS });
  P("scan", f, `for (const file of sources(SRC)) {
      const rel = relative(SRC, file);`, `for (const { file, key: rel } of machineSources()) {`, "iterates the four trees, keyed by layer");
  P("scan", f, `readFileSync(join(SRC, "adapters/git/worktree.ts"), "utf8")`, `readFileSync(join(REPO, "packages/adapters/src/git/worktree.ts"), "utf8")`, "worktree.ts is in packages/adapters", { exist: ["packages/adapters/src/git/worktree.ts"] });
  K(f, "the EXEMPT file names (application/repo-map.ts, application/pulls.ts) get their feature folder");
}

{
  const f = "packages/application/src/evidence/__tests__/evidence-publisher.test.ts";
  P("scan", f, `const SRC = join(dirname(fileURLToPath(import.meta.url)), "..");
const ALLOWED`, `${scanSnippet(f)}
const ALLOWED`, "scans the whole machine src: now the four trees", { exist: SRC_TREE_PATHS });
  P("scan", f, `const sources = (dir: string): string[] =>
  readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return name === "node_modules" ? [] : sources(path);
    return name.endsWith(".ts") && !name.endsWith(".test.ts") ? [path] : [];
  });
`, "", "the old walker; machineSources() replaces it");
  P("scan", f, `for (const file of sources(SRC)) {
      const rel = relative(SRC, file);`, `for (const { file, key: rel } of machineSources()) {`, "iterates the four trees, keyed by layer");
  K(f, "ALLOWED and the storage exemption name application/evidence-publish.ts, domain/evidence-markdown.ts, application/evidence-storage.ts");
}

{
  const f = "packages/application/src/slack/__tests__/slack-writes.test.ts";
  P("scan", f, `const SRC = join(import.meta.dirname, "..");
const files = (dir: string): string[] =>
  readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? files(path) : path.endsWith(".ts") && !path.endsWith(".test.ts") ? [path] : [];
  });`, scanSnippet(f), "scans the whole machine src: now the four trees", { exist: SRC_TREE_PATHS });
  P("scan", f, `const sources = files(SRC).map((path) => ({ path: relative(SRC, path), text: code(readFileSync(path, "utf8")) }));`,
    `const sources = machineSources().map(({ file, key }) => ({ path: key, text: code(readFileSync(file, "utf8")) }));`, "paths are keyed by layer");
  // The last assertion sorts what it finds; its expected list must be sorted by the new keys.
  const hubs = ["application/slack-hub.ts", "application/slack-inbox.ts", "application/slack-send.ts", "application/threads.ts"];
  P("scan", f, `.toEqual(${JSON.stringify(hubs).replace(/","/g, '", "')});`, `.toEqual(${JSON.stringify(hubs.map(newKey).sort()).replace(/","/g, '", "')});`, "the sorted list of files that build a SlackSender, by new key");
  P("scan", f, "// The source test (the pattern of `packages/contracts/src/engines.test.ts`)", "// The source test (the pattern of `packages/contracts/src/engines/__tests__/engines.test.ts`)", "the engines test moved");
  K(f, "DOOR, the Tap/standing exemptions and the sender's own file are named by key");
}

{
  const f = "packages/domain/src/tasks/__tests__/reserved-kinds.test.ts";
  P("scan", f, `import { readFileSync, readdirSync, statSync } from "node:fs";
import { join } from "node:path";`, `import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";`, "the scan needs relative()");
  P("scan", f, `const sources = (dir: string): string[] =>
  readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return name === "node_modules" ? [] : sources(path);
    return /\\.ts$/.test(name) && !/\\.test\\.ts$/.test(name) ? [path] : [];
  });`, scanSnippet(f), "scans the whole machine src: now the four trees", { exist: SRC_TREE_PATHS });
  P("scan", f, `for (const file of sources(join(import.meta.dirname, ".."))) {`, `for (const { file } of machineSources()) {`, "iterates the four trees");
}

{
  // The inbox's direction test resolved relative imports between files named by their old path. After the move a file reaches another
  // feature through an alias or a package subpath, so an import is read as a key too: "@domain/inbox" and "@hardness/domain/inbox" are the
  // feature folder's index, which is where the inbox files are reached from outside.
  const f = "apps/machine/src/bootstrap/areas/__tests__/inbox.test.ts";
  P("scan", f, `import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";`, `import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";`, "the scan needs relative()");
  P("scan", f, `  const SRC = join(import.meta.dirname, "../..");
  const files = (readdirSync(SRC, { recursive: true }) as string[]).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts") && !f.startsWith("test/"));
  const imports = (file: string) => [...readFileSync(join(SRC, file), "utf8").matchAll(/from "(\\.[^"]+)"/g)].map((m) => join(file, "..", m[1]!));
  const INBOX = /^(domain\\/inbox(-notices)?|application\\/inbox(-store)?|adapters\\/persistence\\/inbox-store|adapters\\/http\\/routes\\/inbox\\.(routes|openapi)|bootstrap\\/areas\\/inbox)\\.ts$/;
`, `  const REPO = join(import.meta.dirname, ${upSegs(f)});
  // RFC 0016: the machine's code is three layer packages and the app. A file's key is its layer and its path inside the package.
  const TREES: Array<[layer: string, dir: string]> = [["domain", "packages/domain/src"], ["application", "packages/application/src"], ["adapters", "packages/adapters/src"], ["", "apps/machine/src"]];
  const keyed = TREES.flatMap(([layer, dir]) =>
    (readdirSync(join(REPO, dir), { recursive: true }) as string[])
      .filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts") && !f.split("/").includes("__tests__") && !f.split("/").includes("node_modules"))
      .map((f) => ({ file: join(REPO, dir, f), key: join(layer, f) })),
  );
  const files = keyed.map((k) => k.key);
  const fileOf = new Map(keyed.map((k) => [k.key, k.file]));
  /** What a file imports, as keys: a relative import resolves to the file's key; an alias or a package subpath (\`@domain/x\`, \`@hardness/domain/x\`) to the feature's index. */
  const imports = (key: string) =>
    [...readFileSync(fileOf.get(key)!, "utf8").matchAll(/from "([^"]+)"/g)].flatMap((m) => {
      const spec = m[1]!;
      const pkg = /^@(?:hardness\\/)?(domain|application|adapters)\\/([^/]+)/.exec(spec);
      if (pkg) return [\`\${pkg[1]}/\${pkg[2]}/index.ts\`];
      return spec.startsWith(".") ? [join(key, "..", spec)] : [];
    });
  const INBOX = /^(domain\\/inbox\\/(inbox|inbox-notices|index)|application\\/inbox\\/(inbox|inbox-store|index)|adapters\\/persistence\\/inbox\\/inbox-store|adapters\\/http\\/routes\\/inbox\\/inbox\\.(routes|openapi)|bootstrap\\/areas\\/inbox)\\.ts$/;
`, "the direction test reads the four trees and resolves aliases", { exist: ["packages/domain/src", "packages/application/src", "packages/adapters/src", "apps/machine/src"] });
  P("scan", f, `    const own = files.filter((f) => INBOX.test(f));
    expect(own).toHaveLength(8);`, `    // The two index.ts files are the feature folders' public API; the other eight are the inbox's own files (as before the move).
    const own = files.filter((f) => INBOX.test(f) && !f.endsWith("/index.ts"));
    expect(own).toHaveLength(8);`, "index.ts of the two feature folders are not counted in the eight");
  P("scan", f, `    for (const f of ["domain/inbox.ts", "domain/inbox-notices.ts"]) expect(imports(f).filter((i) => !i.startsWith("domain/")), f).toEqual([]);
    for (const f of ["application/inbox.ts", "application/inbox-store.ts", "application/poke.ts"]) expect(imports(f).filter((i) => i.startsWith("adapters/") || i.startsWith("bootstrap/")), f).toEqual([]);`,
    `    for (const f of ["domain/inbox/inbox.ts", "domain/inbox/inbox-notices.ts"]) expect(imports(f).filter((i) => !i.startsWith("domain/")), f).toEqual([]);
    for (const f of ["application/inbox/inbox.ts", "application/inbox/inbox-store.ts", "application/ops/poke.ts"]) expect(imports(f).filter((i) => i.startsWith("adapters/") || i.startsWith("bootstrap/")), f).toEqual([]);`,
    "the inbox rules' files at their new keys");
}

// ---- 2. tests that read their own file or a neighbour ------------------------------------------------------------------

P("selfread", "apps/machine/src/bootstrap/__tests__/stages.test.ts", `join(dirname(fileURLToPath(import.meta.url)), "stages.ts")`, `join(dirname(fileURLToPath(import.meta.url)), "..", "stages.ts")`, "stages.ts stays in bootstrap/, the test is one folder down", { exist: ["apps/machine/src/bootstrap/stages.ts"] });
P("selfread", "packages/application/src/pipeline/__tests__/retro-text.test.ts", `readFileSync(join(here, file), "utf8")`, `readFileSync(join(here, "..", file), "utf8")`, "retro-outputs.ts, close-task.ts and retro-text.ts sit in pipeline/, the test one folder down", { exist: ["packages/application/src/pipeline/retro-outputs.ts", "packages/application/src/pipeline/close-task.ts", "packages/application/src/pipeline/retro-text.ts"] });
P("selfread", "packages/adapters/src/http/__tests__/openapi-coverage.test.ts", `const HERE = fileURLToPath(new URL(".", import.meta.url));`, `const HERE = fileURLToPath(new URL("..", import.meta.url));`, "the route definitions are scanned from http/, the test is one folder down", { exist: ["packages/adapters/src/http/routes"] });

{
  // luna-config.test reads the stages that consume each wave's keys: sources in three other places now.
  const f = "packages/domain/src/projects/__tests__/luna-config.test.ts";
  const relNew = (oldRel) => relTo(dirOf(f), newOf(posix.join(dirOf(oldOf(f)), oldRel)));
  const arr = (list) => `[${list.map((s) => q(s)).join(", ")}]`;
  const one = ["../application/stages/plan.ts", "../application/stages/ship-monitor.ts", "../application/stages/e2e.ts"];
  const two = ["triage-policy.ts", "fast-lane.ts", "../application/stages/triage-signals.ts", "../application/sla.ts", "../bootstrap/sla-tick.ts"];
  P("selfread", f, `${arr(one)}.map((f) => readFileSync(join(here, f), "utf8"))`, `${arr(one.map(relNew))}.map((f) => readFileSync(join(here, f), "utf8"))`, "the stages that read the wave 8 keys live in application", { exist: one.map((o) => posix.join(dirOf(f), relNew(o))) });
  P("selfread", f, `${arr(two)}.map((f) => readFileSync(join(here, f), "utf8"))`, `${arr(two.map(relNew))}.map((f) => readFileSync(join(here, f), "utf8"))`, "the consumers of the wave 9 keys moved to their feature folders", { exist: two.map((o) => posix.join(dirOf(f), relNew(o))) });
}

// import.meta rebase: tests and sources that find the repo root, the runner folder, docs, evals, prompts, roles or a neighbour.
const REBASE = [
  // [post-move file, how many expressions, why]
  ["apps/machine/src/__tests__/compose.test.ts", 1, "repo root (compose.yaml)"],
  ["packages/adapters/src/docker/__tests__/dockerignore.test.ts", 1, "repo root (.dockerignore, runner/Dockerfile)"],
  ["packages/adapters/src/docker/__tests__/luna-env.test.ts", 1, "apps/machine/runner"],
  ["packages/adapters/src/docker/__tests__/layer-scripts.test.ts", 1, "apps/machine/runner"],
  ["packages/adapters/src/docker/__tests__/runner-dockerfile.test.ts", 1, "apps/machine (runner/, tsconfig.json, the repo root by two more ..)"],
  ["packages/adapters/src/http/__tests__/openapi-file.test.ts", 1, "apps/machine/openapi.json"],
  ["packages/adapters/src/git/__tests__/credential-socket.test.ts", 2, "compose.yaml (the tree depth happens to match: no change)"],
  ["packages/application/src/agents/__tests__/pipeline-records.test.ts", 1, "evals/"],
  ["packages/domain/src/slack/__tests__/slack-rules.test.ts", 1, "docs/agents/slack-triage.md"],
  ["packages/domain/src/shared/__tests__/luna-ci-parity.test.ts", 1, "repo root (.github, luna.yaml, runner/Dockerfile)"],
  ["packages/contracts/src/engines/__tests__/engines.test.ts", 1, "repo root (ROOT of the model-ID scan)"],
  ["packages/contracts/src/__tests__/index.test.ts", 1, "apps/board/src/model.rs"],
  ["packages/contracts/src/__tests__/readme.test.ts", 1, "repo root (.github/README.md)"],
  ["packages/contracts/src/decisions/decision-defaults.ts", 1, "decision-defaults.json moves with it: no change"],
  ["apps/factory/src/__tests__/main.test.ts", 2, "main.ts and runtimes/index.ts"],
  ["apps/factory/src/core/render/__tests__/render.test.ts", null, "prompts/"],
  ["apps/factory/src/core/render/__tests__/render.golden.test.ts", 2, "__golden__/ (moves with the test) and prompts/"],
  ["apps/factory/src/core/render/__tests__/conversation-text.test.ts", 2, "prompts/conversation_reply.md"],
  ["apps/factory/src/core/render/__tests__/data-block.test.ts", 2, "prompts/"],
  ["apps/factory/src/core/render/__tests__/verifying-prompt.test.ts", 1, "prompts/verifying.md"],
  ["apps/factory/src/core/run/__tests__/delegate.test.ts", 1, "the factory root"],
  ["apps/factory/src/core/run/__tests__/fingerprint.test.ts", 1, "the factory root"],
  ["apps/factory/src/core/run/__tests__/roles.test.ts", 1, "roles/"],
  ["apps/factory/src/runtimes/claude/__tests__/mask.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/claude/__tests__/agents.test.ts", 1, "the factory root (roles, prompts, plugin)"],
  ["apps/factory/src/runtimes/eve/__tests__/vision.live.test.ts", 1, "the factory root (test-fixtures/vision)"],
  ["apps/factory/src/runtimes/eve/__tests__/children.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/eve/__tests__/build.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/eve/__tests__/compile.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/conformance/__tests__/instructions.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/conformance/__tests__/eve-subagents.test.ts", 1, "the factory root"],
  ["apps/factory/src/runtimes/conformance/__tests__/eve.test.ts", 1, "the factory root"],
];
for (const [file, want, why] of REBASE) {
  if (want === null) {
    // render.test.ts: ~45 prompt reads; the count is asserted below from the old text.
    const old = oldOf(file);
    const count = readFileSync(join(ROOT, files.has(file) ? file : file), "utf8").split("import.meta.url").length - 1;
    R(file, count, `${why} (${count} reads)`);
    void old;
  } else R(file, want, why);
}

// ---- 3. the contracts model-ID scan ---------------------------------------------------------------------------------------

{
  const f = "packages/contracts/src/engines/__tests__/engines.test.ts";
  P("scan", f, `["packages/contracts/src", "apps/factory/src", "apps/machine/src"]`,
    `["packages/contracts/src", "packages/domain/src", "packages/application/src", "packages/adapters/src", "packages/testing/src", "apps/factory/src", "apps/machine/src"]`,
    "the model-ID scan covers every tree that held code before: contracts, the three layer packages, the test helpers, the factory, the machine app", { exist: ["packages/domain/src", "packages/application/src", "packages/adapters/src", "packages/testing/src"] });
  P("comment", f, "packages/contracts/src/decision-defaults.json, written by", "packages/contracts/src/decisions/decision-defaults.json, written by", "comment names the moved file");
}

// ---- 4. the site's facts, which read contracts files by path --------------------------------------------------------------

{
  const f = "apps/site/scripts/facts.mjs";
  P("site", f, `join(repoRoot, "packages/contracts/src/columns.ts")`, `join(repoRoot, "packages/contracts/src/card/columns.ts")`, "columns.ts moved to card/ (a stale path falls back to index.ts and then fails)", { exist: ["packages/contracts/src/card/columns.ts"] });
  P("site", f, `join(repoRoot, "packages/contracts/src/packs.ts")`, `join(repoRoot, "packages/contracts/src/packs/packs.ts")`, "packs.ts moved to packs/", { exist: ["packages/contracts/src/packs/packs.ts"] });
  P("site", f, `join(repoRoot, "packages/contracts/src/decision-defaults.json")`, `join(repoRoot, "packages/contracts/src/decisions/decision-defaults.json")`, "decision-defaults.json moved to decisions/ (a stale path silently drops decisionDefaults)", { exist: ["packages/contracts/src/decisions/decision-defaults.json"] });
  const t = "apps/site/src/lib/facts.test.ts";
  P("site", t, `  mkdirSync(join(root, "packages/contracts/src"), { recursive: true })`, `  for (const dir of ["", "packs", "decisions", "card"]) mkdirSync(join(root, "packages/contracts/src", dir), { recursive: true })`, "the fake repo needs the folders facts.mjs now reads");
  P("site", t, `join(root, "packages/contracts/src/packs.ts")`, `join(root, "packages/contracts/src/packs/packs.ts")`, "the fake repo writes packs.ts where facts.mjs reads it");
  P("site", t, `join(root, "packages/contracts/src/decision-defaults.json")`, `join(root, "packages/contracts/src/decisions/decision-defaults.json")`, "the fake repo writes the defaults where facts.mjs reads them");
}

// ---- 5. evals ----------------------------------------------------------------------------------------------------------------

{
  const f = "evals/cli.ts";
  P("evals", f, `resolve(EVALS, "..", "packages", "contracts", "src", "decision-defaults.json")`, `resolve(EVALS, "..", "packages", "contracts", "src", "decisions", "decision-defaults.json")`, "pnpm eval defaults --write writes the moved file", { exist: ["packages/contracts/src/decisions/decision-defaults.json"] });
  P("evals", f, "--write updates packages/contracts/src/decision-defaults.json", "--write updates packages/contracts/src/decisions/decision-defaults.json", "usage text names the moved file");
  P("evals", f, "`packages/contracts/src/decision-defaults.json written`", "`packages/contracts/src/decisions/decision-defaults.json written`", "message names the moved file");
  P("evals", f, `"dry run: --write writes packages/contracts/src/decision-defaults.json"`, `"dry run: --write writes packages/contracts/src/decisions/decision-defaults.json"`, "message names the moved file");
}

// ---- 6. the machine container's credential helper ---------------------------------------------------------------------------

{
  const OLD = "/app/apps/machine/src/adapters/git/credential-helper.mjs";
  const NEW = "/app/packages/adapters/src/git/credential-helper.mjs";
  P("container", "compose.yaml", `GIT_CONFIG_VALUE_7: "!node ${OLD}"`, `GIT_CONFIG_VALUE_7: "!node ${NEW}"`, "git's credential helper in the machine container (the machine still runs from source in this phase)", { exist: ["packages/adapters/src/git/credential-helper.mjs"] });
  P("container", "packages/adapters/src/git/__tests__/credential-socket.test.ts", `"${OLD}"`, `"${NEW}"`, "the test replaces this exact string from compose.yaml with the helper's real path", { count: 2 });
}

// ---- 7. images ----------------------------------------------------------------------------------------------------------------

{
  const f = "apps/machine/Dockerfile";
  P("image", f, "# Build context is the repo root (it needs the pnpm workspace and packages/contracts/).", "# Build context is the repo root (it needs the pnpm workspace and the packages: contracts, domain, application, adapters).", "comment");
  P("image", f, `COPY packages/contracts/package.json packages/contracts/
COPY apps/machine/package.json apps/machine/`, `COPY packages/contracts/package.json packages/contracts/
COPY packages/domain/package.json packages/domain/
COPY packages/application/package.json packages/application/
COPY packages/adapters/package.json packages/adapters/
# The test helpers are a dev-only workspace package the layer packages and the machine list; the frozen install needs its manifest, not its source.
COPY packages/testing/package.json packages/testing/
COPY apps/machine/package.json apps/machine/`, "the install layer: a manifest per workspace package the machine reaches (layer order kept: manifests first)");
  P("image", f, `COPY packages/contracts packages/contracts
COPY apps/machine/src apps/machine/src`, `COPY packages/contracts packages/contracts
# The machine still runs from source (tsx): the three layer packages whole, so their tsconfig (the aliases tsx reads) and their src come along.
COPY packages/domain packages/domain
COPY packages/application packages/application
COPY packages/adapters packages/adapters
COPY apps/machine/src apps/machine/src`, "the sources the machine's own src now imports");
}

// ---- 8. machine package: scripts, exports, vitest setup --------------------------------------------------------------------

{
  const f = "apps/machine/package.json";
  const ds = relTo("apps/machine", newOf("apps/machine/src/adapters/persistence/data-source.ts"));
  for (const cmd of ["migration:run", "migration:revert", "migration:generate"]) {
    P("machine-package", f, `${cmd} -d src/adapters/persistence/data-source.ts"`, `${cmd} -d ${ds}"`, "typeorm reads the data source from packages/adapters now", { exist: ["packages/adapters/src/persistence/data-source.ts"] });
  }
  // The exports that pointed into the moved trees. The consumers (evals) import the packages' own subpaths after the move; node refuses an
  // export target outside the package, so these entries cannot be repointed.
  const gone = {
    "./run-once": "./src/application/stages/run-once.ts",
    "./pack-runner": "./src/application/stages/pack-runner.ts",
    "./exec": "./src/adapters/process/exec.ts",
    "./design-bridge": "./src/application/stages/design-bridge.ts",
    "./mcp-replay": "./src/adapters/mcp/replay.ts",
    "./credentials": "./src/adapters/credentials/index.ts",
    "./docker": "./src/adapters/docker/docker.ts",
    "./egress-kind": "./src/domain/egress-kind.ts",
    "./policy": "./src/application/policy.ts",
  };
  for (const [key, target] of Object.entries(gone)) {
    P("machine-package", f, `    ${q(key)}: ${q(target)},\n`, "", `export ${key} named a file that left apps/machine/src (evals now imports the layer packages; a target outside the package is invalid)`);
  }
  P("machine-package", f, `    "./decisions": "./src/bootstrap/decisions.ts"\n  },`, `    "./decisions": "./src/bootstrap/decisions.ts"\n  },`, "the four exports that stay (telemetry, egress, config, decisions) point at files that did not move", { exist: ["apps/machine/src/bootstrap/telemetry.ts", "apps/machine/src/bootstrap/egress.ts", "apps/machine/src/config.ts", "apps/machine/src/bootstrap/decisions.ts"] });
  const v = "apps/machine/vitest.config.ts";
  const setup = relTo("apps/machine", newOf("apps/machine/src/test/openapi-conformance.ts"));
  P("machine-package", v, `// Every answer the tests see is held to GET /openapi.json (src/test/openapi-conformance.ts).
      setupFiles: ["src/test/openapi-conformance.ts"],`, `// Every answer the tests see is held to GET /openapi.json (packages/testing/src/openapi-conformance.ts).
      setupFiles: [${q(setup)}],`, "the helper moved to @hardness/testing (the three layer packages need the same setup file)", { exist: ["packages/testing/src/openapi-conformance.ts"] });
}

// ---- 9. CI and luna.yaml: the machine's tests are now four projects ----------------------------------------------------------

{
  const FILTERS = "--filter @hardness/domain --filter @hardness/application --filter @hardness/adapters --filter @hardness/machine";
  // One Postgres database serves the packages that open one: they must not run at the same time (the machine's vitest config says so for files).
  const testCmd = `pnpm ${FILTERS} --workspace-concurrency=1 test`;
  const typecheckCmd = `pnpm ${FILTERS} --filter @hardness/testing typecheck`;
  P("ci", ".github/workflows/validate.yml", "run: pnpm --filter @hardness/machine test", `run: ${testCmd}`, "the machine's tests live in domain, application, adapters and the app: one command, one at a time (they share a test database)");
  P("ci", ".github/workflows/validate.yml", "run: pnpm --filter @hardness/machine typecheck", `run: ${typecheckCmd}`, "typecheck covers the same projects, plus the test helpers");
  const globs = `["apps/machine/**", "packages/domain/**", "packages/application/**", "packages/adapters/**", "packages/testing/**", "packages/contracts/**", "config/**", "pnpm-workspace.yaml", "pnpm-lock.yaml"]`;
  const oldGlobs = `["apps/machine/**", "packages/contracts/**", "config/**", "pnpm-workspace.yaml", "pnpm-lock.yaml"]`;
  P("ci", "luna.yaml", `    run: pnpm --filter @hardness/machine typecheck\n    paths: ${oldGlobs}`, `    run: ${typecheckCmd}\n    paths: ${globs}`, "luna.yaml mirrors validate.yml (luna-ci-parity.test pins it), and a change in a layer package runs the machine's checks");
  P("ci", "luna.yaml", `    run: pnpm --filter @hardness/machine test\n    paths: ${oldGlobs}`, `    run: ${testCmd}\n    paths: ${globs}`, "same, for the tests");
}

// ===================================================================================================================== run

if (failures.length > 0) {
  console.error(`post-move: ${failures.length} patch(es) failed (nothing written):\n`);
  for (const f of failures) console.error(`  - ${f}\n`);
  process.exit(1);
}

const missing = [];
for (const { file, path } of exists) {
  const rel = path.startsWith("/") ? path : path;
  const base = rel.split("/").filter(Boolean).join("/");
  const abs = existsSync(join(ROOT, base)) ? true : existsSync(join(ROOT, dirOf(file), path));
  if (!abs) missing.push(`${file}: ${path}`);
}
if (missing.length > 0) {
  console.error(`post-move: ${missing.length} path(s) a patch leaves in a file do not exist:\n${missing.map((m) => `  - ${m}`).join("\n")}`);
  process.exit(1);
}

if (!DRY) {
  for (const file of touched) writeFileSync(join(ROOT, file), files.get(file));
  for (const file of rebased) ledger[file] = sha(files.get(file));
  writeFileSync(LEDGER, `${JSON.stringify(ledger, null, 2)}\n`);
}
for (const line of log) console.log(line);
console.log(`\npost-move: ${DRY ? "dry run, nothing written; " : ""}${Object.entries(stats).map(([k, v]) => `${k} ${v}`).join(", ")}; ${touched.size} file(s) changed; ${exists.length} path(s) checked`);
