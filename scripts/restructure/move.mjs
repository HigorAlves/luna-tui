#!/usr/bin/env node
// RFC 0016 phase 2: the move. Applies scripts/restructure/{machine,contracts,factory}-map.json with `git mv`,
// rewrites every import specifier, generates the feature barrels, scaffolds packages/{domain,application,adapters,testing}
// and runs `pnpm install`. Deterministic; run it once from a clean checkout:
//
//   node scripts/restructure/move.mjs [--no-install] [--skip-checks]
//
// It does NOT touch path strings that are not import specifiers (fs reads, Dockerfiles, compose, facts.mjs, docs): post-move.mjs does.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import { builtinModules } from "node:module";
import path from "node:path";

const HERE = import.meta.dirname;
const ROOT = execFileSync("git", ["rev-parse", "--show-toplevel"], { cwd: HERE, encoding: "utf8" }).trim();
const args = new Set(process.argv.slice(2));
const log = (m) => console.log(`[move] ${m}`);
const t0 = Date.now();
const git = (a, opts = {}) => execFileSync("git", a, { cwd: ROOT, encoding: "utf8", maxBuffer: 1 << 28, ...opts });
const abs = (p) => path.join(ROOT, p);
const posix = path.posix;

const LAYERS = new Set(["domain", "application", "adapters"]);
const NEW_PKGS = ["domain", "application", "adapters", "testing"];
const MAPS = ["machine", "contracts", "factory"].map((n) => `scripts/restructure/${n}-map.json`);
const FINDINGS_OLD = new Set(["apps/machine/runner-video/tools/lib/findings.ts", "apps/machine/runner-video/tools/lib/timeline.ts"]);
const FINDINGS_NEW = "packages/domain/src/shared/findings/index.ts";
const SPLIT_FROM = "apps/machine/src/domain/evidence-markdown.ts";

// ---- 0. checks --------------------------------------------------------------------------------------------------
if (!args.has("--skip-checks")) {
  if (git(["status", "--porcelain", "--", "apps", "packages", "evals", "config"]).trim()) {
    console.error("working tree under apps/ packages/ evals/ config/ is not clean; commit or reset first");
    process.exit(1);
  }
  for (const m of MAPS) {
    try {
      execFileSync("node", ["scripts/restructure/check-map.mjs", m], { cwd: ROOT, stdio: "inherit" });
    } catch {
      console.error(`check-map failed for ${m}; aborting before any move`);
      process.exit(1);
    }
  }
}

// ---- 1. load maps -----------------------------------------------------------------------------------------------
const entries = MAPS.flatMap((m) => JSON.parse(fs.readFileSync(abs(m), "utf8")));
/** old path -> new path, for every file that exists. Split parts get virtual keys. */
const moves = new Map();
let split = null;
for (const e of entries) {
  if (e.action === "split") {
    split = e;
    continue;
  }
  moves.set(e.from, e.to);
}
if (!split || split.from !== SPLIT_FROM) throw new Error("expected the evidence-markdown split entry");
const partOf = new Map(); // exported name -> part index
split.parts.forEach((p, i) => {
  for (const n of p.exports) partOf.set(n, i);
  moves.set(`virtual:${i}`, p.to);
});

const tracked = new Set(git(["ls-files", "-z"]).split("\0").filter(Boolean));
const CODE = /\.(ts|tsx|mts|cts|mjs|cjs|js)$/;
const scanFiles = [...tracked].filter((f) => CODE.test(f) && !f.startsWith("apps/site/") && !f.startsWith("apps/board/") && !f.startsWith("scripts/restructure/") && !f.includes("/node_modules/"));
const contents = new Map(scanFiles.map((f) => [f, fs.readFileSync(abs(f), "utf8")]));
const newOf = (old) => moves.get(old) ?? old;

// ---- 2. specifier resolution and rewriting ---------------------------------------------------------------------
const machinePkg = JSON.parse(fs.readFileSync(abs("apps/machine/package.json"), "utf8"));
const machineExports = machinePkg.exports ?? {};

function resolveFile(p) {
  for (const c of [p, `${p}.ts`, `${p}/index.ts`, p.replace(/\.js$/, ".ts")]) if (tracked.has(c)) return c;
  return null;
}

/** Old repo-relative target of a specifier seen in `srcOld`, or null when it is not one of ours. */
function resolveSpec(spec, srcOld) {
  if (spec.startsWith("\0virtual:")) return { old: spec.slice(1), pkg: false };
  if (spec.startsWith(".")) {
    const t = resolveFile(posix.normalize(posix.join(posix.dirname(srcOld), spec)));
    return t ? { old: t, pkg: false } : null;
  }
  const m = spec.match(/^@hardness\/machine\/(.+)$/);
  if (m) {
    const target = machineExports[`./${m[1]}`];
    if (!target) return null;
    const t = resolveFile(posix.normalize(posix.join("apps/machine", target)));
    return t ? { old: t, pkg: true } : null;
  }
  return null;
}

function loc(p) {
  let m = p.match(/^packages\/(domain|application|adapters)\/src\/([^/]+)\/.+$/);
  if (m) return { root: `packages/${m[1]}`, layer: m[1], feat: m[2] };
  m = p.match(/^packages\/(testing|contracts)\/src\/(.+)$/);
  if (m) return { root: `packages/${m[1]}`, layer: m[1], feat: m[2].includes("/") ? m[2].split("/")[0] : "" };
  m = p.match(/^(apps\/[^/]+|packages\/[^/]+|config\/[^/]+|evals)\//);
  return { root: m ? m[1] : "", layer: null, feat: "" };
}
const rel = (from, to) => {
  const r = posix.relative(posix.dirname(from), to);
  return r.startsWith(".") ? r : `./${r}`;
};
function specFor(srcNew, tgtNew) {
  const s = loc(srcNew);
  const t = loc(tgtNew);
  if (s.root === t.root) {
    if (LAYERS.has(t.layer) && s.feat !== t.feat) return `@${t.layer}/${tgtNew.slice(`${t.root}/src/`.length)}`;
    return rel(srcNew, tgtNew);
  }
  if (LAYERS.has(t.layer)) return `@hardness/${t.layer}/${t.feat}`;
  if (t.layer === "testing") return `@hardness/testing/${tgtNew.slice("packages/testing/src/".length).replace(/\.ts$/, "")}`;
  if (tgtNew === "packages/contracts/src/index.ts") return "@hardness/contracts";
  return rel(srcNew, tgtNew);
}

const SPEC_RE = /(\bfrom\s*|\bimport\s*\(?\s*|\b(?:vi|jest)\.\w+\s*(?:<[^>]*>)?\(\s*|\brequire\s*\(\s*)(["'])([^"'\n]+)\2/g;
const NAMED_RE = /\b(import|export)(\s+type)?\s*\{([^}]*)\}\s*from\s*(["'])([^"'\n]+)\4\s*;?/g;
const edges = new Map(); // old src -> Set(old target), for the reverse-reachability the vitest setup needs
const stats = { rewritten: 0, files: 0, unresolved: 0 };

/** The `import { a, b } from "<evidence-markdown>"` statements, split by the part each name now lives in. */
function splitNamedStatements(text, srcOld) {
  text = text.replace(/(const\s*\{([^}]*)\}\s*=\s*await\s+import\(\s*)(["'])([^"'\n]+)\3/g, (whole, lead, names, q, spec) => {
    const r = spec.startsWith(".") ? resolveSpec(spec, srcOld) : null;
    if (!r || r.old !== SPLIT_FROM) return whole;
    const idx = new Set(names.split(",").map((s) => s.trim().split(/\s*:\s*/)[0]).filter(Boolean).map((n) => partOf.get(n)));
    if (idx.size !== 1 || idx.has(undefined)) throw new Error(`${srcOld}: dynamic import of ${SPLIT_FROM} spans several parts`);
    return `${lead}${q}\0virtual:${[...idx][0]}${q}`;
  });
  return text.replace(NAMED_RE, (stmt, kw, typeKw, names, q, spec) => {
    const r = spec.startsWith(".") ? resolveSpec(spec, srcOld) : null;
    if (!r || r.old !== SPLIT_FROM) return stmt;
    const groups = new Map();
    for (const raw of names.split(",").map((s) => s.trim()).filter(Boolean)) {
      const bare = raw.replace(/^type\s+/, "").split(/\s+as\s+/)[0].trim();
      if (!partOf.has(bare)) throw new Error(`${srcOld}: ${bare} is not in any part of ${SPLIT_FROM}`);
      const i = partOf.get(bare);
      groups.set(i, [...(groups.get(i) ?? []), raw]);
    }
    return [...groups.entries()].sort((a, b) => a[0] - b[0]).map(([i, list]) => `${kw}${typeKw ?? ""} { ${list.join(", ")} } from ${q}\0virtual:${i}${q};`).join("\n");
  });
}

function rewriteText(text, srcOld, srcNew) {
  const seen = new Set();
  const out = text.replace(SPEC_RE, (whole, lead, q, spec) => {
    const r = resolveSpec(spec, srcOld);
    if (!r) {
      if (spec.startsWith(".")) stats.unresolved++;
      return whole;
    }
    seen.add(r.old);
    if (r.old === SPLIT_FROM) throw new Error(`${srcOld}: unsplit import of ${SPLIT_FROM} (${spec})`);
    let tgtNew = moves.get(r.old) ?? r.old;
    if (FINDINGS_OLD.has(r.old) && !srcOld.startsWith("apps/machine/runner-video/")) tgtNew = FINDINGS_NEW;
    if (srcNew === srcOld && tgtNew === r.old && !spec.startsWith("\0")) return whole;
    const next = leakers.has(srcOld) && /^packages\/(domain|application|adapters|testing)\//.test(tgtNew) && loc(srcNew).root !== loc(tgtNew).root ? rel(srcNew, tgtNew) : specFor(srcNew, tgtNew);
    if (next === spec) return whole;
    stats.rewritten++;
    const mark = /^@hardness\/(domain|application|adapters)\//.test(next) ? `\u0001${tgtNew}` : "";
    return `${lead}${q}${next}${mark}${q}`;
  });
  edges.set(srcOld, seen);
  return out;
}

// Files that stay in apps/machine but that moved code imports (config.ts today: the composition root leaking into the layers).
// They reach the layers by deep relative paths, not barrels: through a barrel they would load app.ts before their own constants exist
// (a TDZ cycle config -> adapters/http -> app -> config). Phase 3 removes the leak and this exception with it.
const leakers = new Set();
{
  const targetsOf = (old) => {
    const out = [];
    for (const m of contents.get(old).matchAll(SPEC_RE)) {
      const r = resolveSpec(m[3], old);
      if (r) out.push(r.old);
    }
    return out;
  };
  const isLayer = (p) => /^packages\/(domain|application|adapters|testing)\//.test(p);
  const queue = [];
  for (const old of contents.keys()) {
    if (!isLayer(newOf(old))) continue;
    for (const t of targetsOf(old)) if (newOf(t).startsWith("apps/machine/src/") && !leakers.has(t)) (leakers.add(t), queue.push(t));
  }
  while (queue.length) {
    const cur = queue.pop();
    if (!contents.has(cur)) continue;
    for (const t of targetsOf(cur)) if (newOf(t).startsWith("apps/machine/src/") && !leakers.has(t)) (leakers.add(t), queue.push(t));
  }
  // A vitest setupFile runs before the test file's vi.mock calls: through a barrel it would load (and cache) half the adapters first.
  leakers.add("apps/machine/src/test/openapi-conformance.ts");
  log(`${leakers.size} apps/machine file(s) imported from the layers keep deep relative imports: ${[...leakers].join(", ")}`);
}

// ---- 3. rewrite every scanned file (in memory) ---------------------------------------------------------------------
const outText = new Map(); // new path -> text
for (const [old, text] of contents) {
  if (old === SPLIT_FROM) continue;
  const nu = newOf(old);
  const pre = text.includes("evidence-markdown") ? splitNamedStatements(text, old) : text;
  const next = rewriteText(pre, old, nu);
  outText.set(nu, next);
  stats.files++;
}
// \0virtual:N specifiers were rewritten through resolveSpec above; their targets are the part files.

// ---- 4. the split --------------------------------------------------------------------------------------------------
{
  const lines = contents.get(SPLIT_FROM).split("\n");
  const chunk = (name) => {
    const i = lines.findIndex((l) => new RegExp(`^export (?:async )?(?:const|function|let|class) ${name}\\b`).test(l));
    if (i < 0) throw new Error(`split: no export ${name}`);
    let a = i;
    while (a > 0 && /^(\/\*\*| \*|\/\/)/.test(lines[a - 1])) a--;
    let z = i;
    if (lines[i].trimEnd().endsWith("{")) {
      while (lines[z] !== "}") z++;
    }
    return [a, z];
  };
  const take = (names) => names.map(chunk).sort((x, y) => x[0] - y[0]);
  const piece = (names) => take(names).map(([a, z]) => lines.slice(a, z + 1).join("\n")).join("\n\n");
  const sanitize = split.parts.filter((p) => p.feature === "shared");
  const redactPart = sanitize.find((p) => p.exports.includes("redact"));
  const safePart = sanitize.find((p) => p.exports.includes("safe"));
  const mdPart = split.parts.find((p) => p.feature !== "shared");
  const findingsFromSanitize = "../findings/index.ts";
  outText.set(redactPart.to, `// The token shapes and \`redact\`, split out of the evidence markdown (RFC 0016) so that anything printing someone else's text needs no dependency on evidence.\nimport { TOKEN_SHAPES } from "${findingsFromSanitize}";\n\n${piece(redactPart.exports).replace("= TOKEN_SHAPES;", "= TOKEN_SHAPES;")}\n`);
  outText.set(safePart.to, `// \`safe\` and \`breakLinks\`: a line of someone else's text made safe to print on a public page (split out of the evidence markdown, RFC 0016).\nimport { redact } from "./redact.ts";\n\n${piece(safePart.exports)}\n`);
  const drop = new Set();
  for (const [a, z] of take([...redactPart.exports, ...safePart.exports])) for (let k = a; k <= z + 1 && k < lines.length; k++) drop.add(k);
  const mdLines = lines.filter((_, k) => !drop.has(k));
  let md = mdLines.join("\n");
  md = md.replace(/import \{ TOKEN_SHAPES \} from "[^"]+";\n/, `import { safe } from "@domain/shared/sanitize/safe.ts";\n`);
  if (/\bredact\(/.test(md.replace(/^\/\/.*$/gm, ""))) md = md.replace(`import { safe }`, `import { redact } from "@domain/shared/sanitize/redact.ts";\nimport { safe }`);
  outText.set(mdPart.to, md.replace(/\n{3,}/g, "\n\n"));
}

// ---- 5. git mv + write ---------------------------------------------------------------------------------------------
const toMove = [...moves.entries()].filter(([from, to]) => !from.startsWith("virtual:") && from !== to);
log(`moving ${toMove.length} files`);
for (const [from, to] of toMove) {
  if (from === SPLIT_FROM) continue;
  fs.mkdirSync(path.dirname(abs(to)), { recursive: true });
  git(["mv", from, to]);
}
// the split original becomes evidence/markdown.ts (git mv keeps its history), the sanitizer parts are new files
fs.mkdirSync(path.dirname(abs(moves.get("virtual:2"))), { recursive: true });
git(["mv", SPLIT_FROM, split.parts.find((p) => p.feature !== "shared").to]);
const MARK = /\u0001[^"'\n]*/g;
for (const [p, text] of outText) {
  fs.mkdirSync(path.dirname(abs(p)), { recursive: true });
  const f = abs(p);
  const plain = text.replace(MARK, "");
  if (!fs.existsSync(f) || fs.readFileSync(f, "utf8") !== plain) fs.writeFileSync(f, plain);
}
// non-TS files that moved with their neighbours are already covered by the maps (git mv above)

// ---- 6. barrels ---------------------------------------------------------------------------------------------------
const allFinal = () => git(["ls-files", "-z", "--cached", "--others", "--exclude-standard"]).split("\0").filter(Boolean);
const readFinal = (p) => (outText.has(p) ? outText.get(p) : fs.readFileSync(abs(p), "utf8"));
const isTest = (p) => /(^|\/)__tests__\//.test(p) || /\.test\.ts$/.test(p);

function parseExports(file, memo = new Map(), stack = new Set()) {
  // -> Map name -> { origin, type }
  if (memo.has(file)) return memo.get(file);
  if (stack.has(file)) return new Map();
  stack.add(file);
  const res = new Map();
  const text = fs.existsSync(abs(file)) ? fs.readFileSync(abs(file), "utf8") : readFinal(file);
  const clean = text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
  const add = (name, origin, type) => res.set(name, { origin, type });
  for (const m of clean.matchAll(/^export\s+(?:declare\s+)?(?:abstract\s+)?(?:async\s+)?(const\s+enum|const|let|var|function\*?|class|interface|type|enum)\s+([A-Za-z0-9_$]+)/gm)) {
    add(m[2], `${file}:${m[2]}`, m[1] === "interface" || m[1] === "type");
  }
  for (const m of clean.matchAll(/^export\s+(type\s+)?\{([^}]*)\}(?:\s*from\s*["']([^"']+)["'])?/gm)) {
    const target = m[3] ? posix.normalize(posix.join(posix.dirname(file), m[3])) : null;
    for (const raw of m[2].split(",").map((s) => s.trim()).filter(Boolean)) {
      const isType = !!m[1] || /^type\s/.test(raw);
      const parts = raw.replace(/^type\s+/, "").split(/\s+as\s+/);
      const orig = parts[0].trim();
      const pub = (parts[1] ?? parts[0]).trim();
      add(pub, target ? `${target}:${orig}` : `${file}:${orig}`, isType);
    }
  }
  for (const m of clean.matchAll(/^export\s+\*\s+as\s+([A-Za-z0-9_$]+)\s+from/gm)) add(m[1], `${file}:*${m[1]}`, false);
  for (const m of clean.matchAll(/^export\s+(type\s+)?\*\s+from\s*["']([^"']+)["']/gm)) {
    const target = posix.normalize(posix.join(posix.dirname(file), m[2]));
    const resolved = [target, `${target}.ts`, `${target}/index.ts`].find((c) => fs.existsSync(abs(c)) || outText.has(c));
    if (!resolved) continue;
    for (const [n, v] of parseExports(resolved, memo, stack)) if (!res.has(n)) res.set(n, { origin: v.origin, type: v.type || !!m[1] });
  }
  stack.delete(file);
  memo.set(file, res);
  return res;
}

const finalFiles = allFinal();
const featureFiles = new Map(); // "pkg/feat" -> [files]
for (const p of finalFiles) {
  const m = p.match(/^packages\/(domain|application|adapters|contracts)\/src\/([^/]+)\/(.+)$/);
  if (!m || m[2] === "__tests__") continue;
  if (!/\.ts$/.test(p) || isTest(p)) continue;
  const key = `${m[1]}/${m[2]}`;
  featureFiles.set(key, [...(featureFiles.get(key) ?? []), p]);
}
const conflicts = [];
const conflictFile = new Map(); // barrel file -> Map(name -> exported alias)
const memo = new Map();
const barrels = new Map(); // feature dir -> list of exported feature
for (const key of [...featureFiles.keys()].sort()) {
  const [pkg, feat] = key.split("/");
  const dir = `packages/${pkg}/src/${feat}`;
  const indexPath = `${dir}/index.ts`;
  const files = featureFiles.get(key).filter((f) => f !== indexPath).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const owner = new Map(); // name -> origin
  let head = "";
  const reexported = new Set();
  if (fs.existsSync(abs(indexPath))) {
    // an index.ts that moved here already: keep it, add what it does not re-export
    head = readFinal(indexPath).replace(/\s+$/, "") + "\n";
    for (const m of head.matchAll(/^export\s+(?:type\s+)?\*\s+from\s*["']([^"']+)["']/gm)) reexported.add(posix.normalize(posix.join(dir, m[1])));
    for (const [n, v] of parseExports(indexPath, memo)) owner.set(n, v.origin);
  }
  const lines = [];
  for (const f of files) {
    const relp = posix.relative(dir, f);
    if (reexported.has(f)) continue;
    const names = parseExports(f, memo);
    if (names.size === 0) {
      lines.push(`export * from "./${relp}";`);
      continue;
    }
    const clash = [...names].filter(([n, v]) => owner.has(n) && owner.get(n) !== v.origin);
    for (const [n, v] of names) if (!owner.has(n)) owner.set(n, v.origin);
    if (clash.length === 0) {
      lines.push(`export * from "./${relp}";`);
      continue;
    }
    const dropped = new Set(clash.map(([n]) => n));
    conflicts.push({ barrel: indexPath, file: f, dropped: [...dropped].sort() });
    const keep = [...names].filter(([n]) => !dropped.has(n)).sort((a, b) => (a[0] < b[0] ? -1 : 1));
    const vals = keep.filter(([, v]) => !v.type).map(([n]) => n);
    const types = keep.filter(([, v]) => v.type).map(([n]) => n);
    const stem = posix.basename(f).replace(/\.ts$/, "").replace(/[^A-Za-z0-9]/g, "_");
    const aliased = (n) => `${n}_from_${stem}`;
    const dropV = clash.filter(([, v]) => !v.type).map(([n]) => `${n} as ${aliased(n)}`);
    const dropT = clash.filter(([, v]) => v.type).map(([n]) => `${n} as ${aliased(n)}`);
    conflictFile.set(f, new Map([...dropped].map((n) => [n, aliased(n)])));
    if (vals.length || dropV.length) lines.push(`export { ${[...vals, ...dropV].join(", ")} } from "./${relp}";`);
    if (types.length || dropT.length) lines.push(`export type { ${[...types, ...dropT].join(", ")} } from "./${relp}";`);
    if (!vals.length && !types.length) lines.push(`// ${relp}: every export clashes with an earlier file in this barrel`);
  }
  const body = `${head}${head && lines.length ? "\n" : ""}${lines.join("\n")}${lines.length ? "\n" : ""}`;
  fs.writeFileSync(abs(indexPath), body);
  barrels.set(key, indexPath);
}
// the one runner-video re-export (image code; tsdown bundles it)
fs.mkdirSync(path.dirname(abs(FINDINGS_NEW)), { recursive: true });
const toLib = posix.relative(posix.dirname(FINDINGS_NEW), "apps/machine/runner-video/tools/lib");
fs.writeFileSync(
  abs(FINDINGS_NEW),
  `// The one file allowed to import outside the packages (RFC 0016): the runner-video image installs its tools with npm and copies only tools/, so the library stays there.\nexport * from "${toLib}/findings.ts";\nexport * from "${toLib}/timeline.ts";\n`,
);
// the findings re-export was generated after the shared barrel; regenerate the shared barrel line if missing
{
  const shared = abs("packages/domain/src/shared/index.ts");
  const txt = fs.readFileSync(shared, "utf8");
  if (!txt.includes("./findings/index.ts")) fs.appendFileSync(shared, `export * from "./findings/index.ts";\n`);
}
log(`${barrels.size} barrels, ${conflicts.length} conflicting file(s) switched to explicit exports`);
for (const c of conflicts) log(`  conflict: ${c.barrel} <- ${posix.basename(c.file)} drops ${c.dropped.join(", ")}`);

// consumers of a clashing name get it under its alias from the barrel, so nothing silently picks the other declaration
{
  let fixed = 0;
  for (const [p, text] of outText) {
    if (!text.includes("\u0001")) continue;
    const next = text.replace(NAMED_RE, (stmt, kw, typeKw, names, q, spec) => {
      const i = spec.indexOf("\u0001");
      if (i < 0) return stmt;
      const tgt = spec.slice(i + 1);
      const alias = conflictFile.get(tgt);
      if (!alias) return stmt;
      const list = names.split(",").map((x) => x.trim()).filter(Boolean).map((raw) => {
        const isType = /^type\s/.test(raw);
        const parts = raw.replace(/^type\s+/, "").split(/\s+as\s+/);
        const a = alias.get(parts[0].trim());
        if (!a) return raw;
        fixed++;
        return `${isType ? "type " : ""}${a} as ${(parts[1] ?? parts[0]).trim()}`;
      });
      return `${kw}${typeKw ?? ""} { ${list.join(", ")} } from ${q}${spec}${q};`;
    });
    const plain = next.replace(MARK, "");
    outText.set(p, plain);
    if (fs.readFileSync(abs(p), "utf8") !== plain) fs.writeFileSync(abs(p), plain);
  }
  log(`${fixed} imported name(s) redirected to a barrel alias`);
}

// ---- 7. reverse reachability for the vitest setup -------------------------------------------------------------------
const reverse = new Map();
for (const [src, tg] of edges) for (const t of tg) reverse.set(t, [...(reverse.get(t) ?? []), src]);
const reach = (start) => {
  const seen = new Set([start]);
  const q = [start];
  while (q.length) for (const s of reverse.get(q.pop()) ?? []) if (!seen.has(s)) (seen.add(s), q.push(s));
  return seen;
};
const dbReach = reach("apps/machine/src/test/database.ts");
const httpReach = reach("apps/machine/src/adapters/http/openapi/conformance.ts");
const pkgUses = new Map(); // root -> {db, http}
for (const [old, nu] of [...contents.keys()].map((o) => [o, newOf(o)])) {
  if (!/\.test\.m?ts$/.test(nu) && !/\.test\.mjs$/.test(nu)) continue;
  const root = loc(nu).root;
  const u = pkgUses.get(root) ?? { db: false, http: false };
  if (dbReach.has(old)) u.db = true;
  if (httpReach.has(old)) u.http = true;
  pkgUses.set(root, u);
}

// ---- 8. testing helper: per-package database name ------------------------------------------------------------------
{
  const f = abs("packages/testing/src/database.ts");
  let t = fs.readFileSync(f, "utf8");
  const before = `export const TEST_DATABASE_URL =\n  process.env.TEST_DATABASE_URL ?? "postgres://hardness:hardness@127.0.0.1:5433/hardness_test";`;
  if (!t.includes(before)) throw new Error("testing/database.ts: TEST_DATABASE_URL declaration not found");
  t = t.replace(
    before,
    `const BASE_DATABASE_URL = process.env.TEST_DATABASE_URL ?? "postgres://hardness:hardness@127.0.0.1:5433/hardness_test";

/** Every package that runs database tests gets its own database (\`<name>_<TEST_DB_SUFFIX>\`), so packages can run at the same time. */
function withSuffix(url: string, suffix: string | undefined): string {
  if (!suffix) return url;
  const u = new URL(url);
  u.pathname = \`\${u.pathname}_\${suffix}\`;
  return u.toString();
}

export const TEST_DATABASE_URL = withSuffix(BASE_DATABASE_URL, process.env.TEST_DB_SUFFIX);`,
  );
  fs.writeFileSync(f, t);
}

// ---- 9. scaffolding -----------------------------------------------------------------------------------------------
const versions = {};
for (const p of ["apps/machine", "apps/factory", "packages/contracts", "evals"]) {
  const j = JSON.parse(fs.readFileSync(abs(`${p}/package.json`), "utf8"));
  for (const k of ["dependencies", "devDependencies"]) for (const [n, v] of Object.entries(j[k] ?? {})) versions[n] ??= v;
}
const BUILTINS = new Set([...builtinModules, ...builtinModules.map((b) => `node:${b}`)]);
const pkgNameOf = (spec) => (spec.startsWith("@") ? spec.split("/").slice(0, 2).join("/") : spec.split("/")[0]);
const ALIAS = /^@(domain|application|adapters)\//;

/** Bare specifiers imported by the files under `root`: Map name -> {prod: bool}. */
function importsUnder(root) {
  const found = new Map();
  for (const p of [...outText.keys()].filter((k) => k.startsWith(`${root}/`) && !k.includes("/node_modules/"))) {
    const text = outText.get(p);
    const test = isTest(p) || /(^|\/)(vitest\.config|tsdown\.config)\.ts$/.test(p);
    for (const m of text.matchAll(SPEC_RE)) {
      const spec = m[3];
      if (spec.startsWith(".") || spec.startsWith("\0") || ALIAS.test(spec) || BUILTINS.has(spec) || spec.startsWith("bun:")) continue;
      const name = pkgNameOf(spec);
      const cur = found.get(name) ?? { prod: false, line: false };
      if (!test) cur.prod = true;
      const ls = text.lastIndexOf("\n", m.index) + 1;
      if (/^\s*(import|export)\b|\bfrom\s*$/.test(text.slice(ls, m.index + m[0].length)) || /^\s*\}?\s*from\b/.test(text.slice(ls))) cur.line = true;
      found.set(name, cur);
    }
  }
  return found;
}

const sortObj = (o) => Object.fromEntries(Object.entries(o).sort(([a], [b]) => (a < b ? -1 : 1)));
const shortName = { "packages/domain": "domain", "packages/application": "application", "packages/adapters": "adapters", "packages/testing": "testing", "apps/machine": "machine", "packages/contracts": "contracts" };

function depsFor(root, selfName) {
  const imps = importsUnder(root);
  const dependencies = {};
  const devDependencies = {};
  for (const [name, { prod }] of [...imps].sort()) {
    if (name === selfName) continue;
    const target = name.startsWith("@hardness/") ? "workspace:*" : versions[name];
    if (!target) {
      if (/^(@[a-z0-9-]+\/)?[a-z][a-z0-9.-]*$/.test(name) && imps.get(name).line) log(`  warn: no version known for ${name} (imported under ${root})`);
      continue;
    }
    // the testing package is only ever a devDependency; everything else a prod import is a dependency
    (prod && name !== "@hardness/testing" ? dependencies : devDependencies)[name] = target;
    if (versions[`@types/${name}`]) devDependencies[`@types/${name}`] = versions[`@types/${name}`];
  }
  return { dependencies, devDependencies };
}

const layerNames = (root) => NEW_PKGS.filter((n) => `packages/${n}` !== root && n !== "testing");
const aliasPaths = (fromRoot, own) => {
  const o = {};
  for (const l of ["domain", "application", "adapters"]) {
    const dir = `packages/${l}`;
    o[`@${l}/*`] = [own === dir ? "./src/*" : `${posix.relative(fromRoot, dir)}/src/*`];
  }
  return o;
};

function featuresOf(pkg) {
  return [...new Set(finalFiles.filter((p) => p.startsWith(`packages/${pkg}/src/`) && /\.ts$/.test(p)).map((p) => p.split("/")[3]).filter((s) => s && !s.endsWith(".ts") && s !== "__tests__"))].sort();
}

const PKG_DEV = { "@hardness/tsdown-config": "workspace:*", "@hardness/typescript-config": "workspace:*", "@hardness/vitest-config": "workspace:*", "@types/node": versions["@types/node"], tsdown: "0.23.7", typescript: versions.typescript, vitest: versions.vitest };

for (const name of NEW_PKGS) {
  const root = `packages/${name}`;
  const pkgName = `@hardness/${name}`;
  const { dependencies, devDependencies } = depsFor(root, pkgName);
  // a layer package that imports another layer only through aliases still needs the others when it reads their source: cycles are expected in this phase
  const exportsMap = {};
  if (name === "testing") exportsMap["./*"] = "./src/*.ts";
  else for (const f of featuresOf(name)) exportsMap[`./${f}`] = `./src/${f}/index.ts`;
  exportsMap["./package.json"] = "./package.json";
  const pj = {
    name: pkgName,
    private: true,
    version: "0.0.0",
    type: "module",
    exports: exportsMap,
    scripts: { test: "vitest run", typecheck: "tsc --noEmit", build: "tsdown", dev: "tsdown --watch" },
    dependencies: sortObj(dependencies),
    devDependencies: sortObj({ ...PKG_DEV, ...devDependencies }),
  };
  fs.mkdirSync(abs(root), { recursive: true });
  fs.writeFileSync(abs(`${root}/package.json`), `${JSON.stringify(pj, null, 2)}\n`);
  const tsconfig = { extends: "@hardness/typescript-config/base.json", include: ["src"], compilerOptions: name === "testing" ? { paths: aliasPaths(root, null) } : { paths: aliasPaths(root, root) } };
  fs.writeFileSync(abs(`${root}/tsconfig.json`), `${JSON.stringify(tsconfig, null, 2)}\n`);
  fs.writeFileSync(abs(`${root}/vitest.config.ts`), vitestConfig(root, name));
  const entry = name === "testing" ? `["src/*.ts"]` : `["src/*/index.ts"]`;
  fs.writeFileSync(abs(`${root}/tsdown.config.ts`), `import { library } from "@hardness/tsdown-config";\n\nexport default library({ entry: ${entry} });\n`);
}

function vitestConfig(root, suffix) {
  const u = pkgUses.get(root) ?? { db: false, http: false };
  const lines = [];
  if (u.db) lines.push(`      // Tests share this package's Postgres database (freshTestDatabase() drops and recreates its schema in each file's beforeAll): serialize the files.`, `      fileParallelism: false,`, `      // Its own database, so packages that run database tests never share one.`, `      env: { TEST_DB_SUFFIX: "${suffix}" },`);
  if (u.http) lines.push(`      // Every answer the tests see is held to GET /openapi.json (packages/testing/src/openapi-conformance.ts).`, `      setupFiles: ["${posix.relative(root, "packages/testing/src/openapi-conformance.ts")}"],`);
  const body = lines.length ? `\n${lines.join("\n")}\n    ` : "";
  return `import { baseConfig } from "@hardness/vitest-config/base";\nimport { defineConfig, mergeConfig } from "vitest/config";\n\nexport default mergeConfig(\n  baseConfig,\n  defineConfig({\n    test: {${body}},\n  }),\n);\n`;
}

// apps/machine
fs.writeFileSync(abs("apps/machine/vitest.config.ts"), vitestConfig("apps/machine", "machine"));
{
  const root = "apps/machine";
  const f = abs(`${root}/package.json`);
  const j = JSON.parse(fs.readFileSync(f, "utf8"));
  const imps = importsUnder(root);
  for (const n of NEW_PKGS) {
    const key = `@hardness/${n}`;
    if (!imps.has(key) && n !== "testing") continue;
    (n === "testing" ? (j.devDependencies ??= {}) : (j.dependencies ??= {}))[key] = "workspace:*";
  }
  // exports that now live in a package are gone; what still lives in apps/machine stays
  j.exports = Object.fromEntries(Object.entries(j.exports ?? {}).filter(([, v]) => tracked.has(posix.normalize(posix.join(root, v))) && newOf(posix.normalize(posix.join(root, v))).startsWith("apps/machine/")));
  j.dependencies = sortObj(j.dependencies);
  j.devDependencies = sortObj(j.devDependencies);
  fs.writeFileSync(f, `${JSON.stringify(j, null, 2)}\n`);
}
// every other consumer: workspace deps on the layer packages it imports now
for (const root of ["apps/factory", "evals", "packages/contracts"]) {
  const f = abs(`${root}/package.json`);
  const j = JSON.parse(fs.readFileSync(f, "utf8"));
  const imps = importsUnder(root);
  let changed = false;
  for (const n of NEW_PKGS) {
    const key = `@hardness/${n}`;
    if (!imps.has(key)) continue;
    const bucket = n === "testing" ? (j.devDependencies ??= {}) : (j.dependencies ??= {});
    if (!bucket[key]) (bucket[key] = "workspace:*", (changed = true));
  }
  if (root === "evals" && j.dependencies?.["@hardness/machine"] && !importsUnder(root).has("@hardness/machine")) {
    delete j.dependencies["@hardness/machine"];
    changed = true;
  }
  if (changed) {
    j.dependencies = sortObj(j.dependencies ?? {});
    if (j.devDependencies) j.devDependencies = sortObj(j.devDependencies);
    fs.writeFileSync(f, `${JSON.stringify(j, null, 2)}\n`);
  }
}

// contracts exports: the root plus one subpath per feature barrel
{
  const f = abs("packages/contracts/package.json");
  const j = JSON.parse(fs.readFileSync(f, "utf8"));
  const ex = { ".": "./src/index.ts" };
  for (const feat of featuresOf("contracts")) if (fs.existsSync(abs(`packages/contracts/src/${feat}/index.ts`))) ex[`./${feat}`] = `./src/${feat}/index.ts`;
  ex["./package.json"] = "./package.json";
  j.exports = ex;
  fs.writeFileSync(f, `${JSON.stringify(j, null, 2)}\n`);
}

// tsconfig: machine keeps its includes; consumers of the layer packages read their source through the aliases
for (const root of ["apps/machine", "evals", "apps/factory"]) {
  if (!importsUnder(root).has("@hardness/domain") && !importsUnder(root).has("@hardness/application") && !importsUnder(root).has("@hardness/adapters")) continue;
  const f = abs(`${root}/tsconfig.json`);
  const j = JSON.parse(fs.readFileSync(f, "utf8"));
  j.compilerOptions = { ...(j.compilerOptions ?? {}), paths: aliasPaths(root, null) };
  fs.writeFileSync(f, `${JSON.stringify(j, null, 2)}\n`);
}
// aliases reach into other layers' source: the testing package reads all three, so does contracts' consumers; contracts needs none

// vitest-config: native tsconfig paths (RFC 0016: Vitest 5 resolves the aliases itself)
{
  const f = abs("config/vitest-config/base.ts");
  const t = fs.readFileSync(f, "utf8");
  if (!t.includes("tsconfigPaths")) fs.writeFileSync(f, t.replace("defineConfig({\n  test: {},", "defineConfig({\n  resolve: { tsconfigPaths: true },\n  test: {},"));
}

// ---- 10. install --------------------------------------------------------------------------------------------------
if (!args.has("--no-install")) {
  log("pnpm install");
  execFileSync("pnpm", ["install", "--no-frozen-lockfile"], { cwd: ROOT, stdio: "inherit" });
}
git(["add", "-A", "--", "apps", "packages", "evals", "config", "pnpm-lock.yaml"]);
log(`done in ${((Date.now() - t0) / 1000).toFixed(1)}s: ${stats.files} files scanned, ${stats.rewritten} specifiers rewritten, ${stats.unresolved} unresolved relative specifiers left alone`);
