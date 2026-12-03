#!/usr/bin/env node
// Builds machine-map.json + leftovers.md for RFC 0016. Re-runnable: `node scripts/restructure/build-machine-map.mjs`.
// Input: taxonomy.txt (the feature assignment of every domain/application file) + the import graph of apps/machine/src.
import fs from "node:fs";
import path from "node:path";
import { files, parseTax, imports, isTest } from "./analyze.mjs";

const here = import.meta.dirname;
const repo = path.resolve(here, "../..");
const machine = path.join(repo, "apps/machine");
const FEATURES = ["tasks","pipeline","planning","build","verify","review","ship","evidence","e2e","sandbox","agents","economy","graph","projects","github","jira","tickets","slack","inbox","compliance","ops","shared"];
const calls = []; // leftovers rows: [file, candidates, chosen, rule]
const call = (file, cand, chosen, rule) => calls.push([file, cand, chosen, rule]);

const tax = parseTax();
const imp = Object.fromEntries(files.map((f) => [f, imports(f)]));
const srcSet = new Set(files);
const isDA = (f) => /^src\/(domain|application)\//.test(f);
const layerOf = (f) => (f.startsWith("src/domain/") ? "domain" : "application");
const short = (f) => f.replace(/^src\//, "").replace(/\.ts$/, "");

// ---- importers by feature (non-test importers, domain + application) -----------------------------------------------------
const feat = Object.fromEntries(Object.entries(tax).map(([k, v]) => [k, v.feature]));
const importers = {}; // target -> Set(importer files)
for (const f of files) {
  if (isTest(f) || !isDA(f)) continue;
  for (const t of imp[f]) if (tax[t] && t !== f) (importers[t] ??= new Set()).add(f);
}
const countBy = (t, featOf = feat) => {
  const m = new Map();
  for (const i of importers[t] ?? []) m.set(featOf[i], (m.get(featOf[i]) || 0) + 1);
  return m;
};
const fmt = (m) => [...m].sort((a, b) => b[1] - a[1]).map(([k, n]) => `${k}:${n}`).join(" ");

// ---- A. "most importers wins" reassignment (own feature has no importer, one other feature has >= 3 and >= 2/3 of them) ----
const SPLIT = "src/domain/evidence-markdown.ts"; // handled as a split, never promoted whole
for (const t of Object.keys(tax)) {
  if (t === SPLIT || feat[t] === "shared") continue; // listed shared in the brief, or the split file
  const m = countBy(t);
  const own = feat[t], total = [...importers[t] ?? []].length;
  const top = [...m].filter(([k]) => k !== own && k !== "shared").sort((a, b) => b[1] - a[1])[0];
  if (top && !(m.get(own) > 0) && top[1] >= 3 && top[1] * 3 >= total * 2) {
    call(t, `${own}:0 ${fmt(m)}`, top[0], "most importers wins (own feature has no importer; one feature holds >= 2/3 of >= 3 importers)");
    feat[t] = top[0];
  }
}

// ---- B. promotion to shared/: >= 4 distinct importing features, no I/O, closed under same-layer imports ---------------------
const impure = (f) => {
  const src = fs.readFileSync(path.join(machine, f), "utf8");
  return /from ['"]node:(?!crypto|path|url|util|buffer|assert)|\bfetch\(/.test(src) || imp[f].some((t) => t.startsWith("src/adapters/") || t === "src/config.ts");
};
const baseShared = new Set(Object.keys(tax).filter((k) => feat[k] === "shared"));
const cand = new Map(); // file -> {features}
const hub = new Set(); // files with >= 4 other importing features (any layer, impure or not): ignored when placing orphan tests
for (const t of Object.keys(tax)) {
  const m = countBy(t);
  const others = [...m].filter(([k]) => k !== feat[t] && k !== "shared");
  if (others.length >= 4) hub.add(t);
  if (feat[t] === "shared" || others.length < 4 || t === SPLIT) continue;
  cand.set(t, others.length);
}
call(SPLIT, fmt(countBy(SPLIT)), "split", "15 importing features; sanitizers (redact/safe/breakLinks) go to shared/sanitize, the renderers stay in evidence/markdown.ts");
const S = new Set([...baseShared, SPLIT, // the split file counts as shared for the closure check: importers that need only the sanitizers are fine, the others are reported in the notes
  ...[...cand.keys()].filter((t) => !impure(t) && !t.startsWith("src/application/stages/"))]);
const SANITIZE = ["SECRET_SHAPES", "redact", "breakLinks", "safe"];
function importedNames(g) {
  const src = fs.readFileSync(path.join(machine, g), "utf8"), names = new Set();
  const re = /import\s+(?:type\s+)?\{([^}]*)\}\s*from\s*["'][^"']*evidence-markdown(?:\.js|\.ts)?["']/g; let m;
  while ((m = re.exec(src))) for (const n of m[1].split(",")) { const nm = n.trim().replace(/^type\s+/, "").split(/\s+as\s+/)[0]; if (nm) names.add(nm); }
  return [...names];
}
const needsRenderer = (g) => importedNames(g).some((n) => !SANITIZE.includes(n));
const blocked = new Map();
for (const t of cand.keys()) {
  if (impure(t)) blocked.set(t, "I/O: imports node:*/adapters/config");
  else if (t.startsWith("src/application/stages/")) blocked.set(t, "stage file (stays in <feature>/stages/)");
}
for (let changed = true; changed; ) {
  changed = false;
  for (const t of [...S]) {
    if (baseShared.has(t) || t === SPLIT) continue;
    const bad = imp[t].find((x) => tax[x] && layerOf(x) === layerOf(t) && (!S.has(x) || (x === SPLIT && needsRenderer(t))));
    if (bad) { S.delete(t); blocked.set(t, `imports ${short(bad)} (${feat[bad]}), which is not shared`); changed = true; }
  }
}
for (const t of cand.keys()) {
  const m = countBy(t);
  if (S.has(t)) { call(t, `${feat[t]}: ${fmt(m)}`, "shared", `${cand.get(t)} distinct importing features (>= 4) and no I/O; its same-layer imports are all shared`); }
  else call(t, `${feat[t]}: ${fmt(m)}`, feat[t], `${cand.get(t)} importing features (>= 4) but not shared: ${blocked.get(t)}; kept in owner`);
}
// a file listed shared in the brief must not depend on a feature: its same-layer dependencies are pulled into shared too
for (let changed = true; changed; ) {
  changed = false;
  for (const t of [...S]) {
    if (t === SPLIT) continue;
    for (const x of imp[t]) if (tax[x] && layerOf(x) === layerOf(t) && !S.has(x) && x !== SPLIT) {
      S.add(x); changed = true;
      call(x, `${feat[x]}: ${fmt(countBy(x))}`, "shared", `pulled into shared: imported by shared file ${short(t)} (shared may not depend on a feature)`);
    }
  }
}
S.delete(SPLIT);
for (const t of S) feat[t] = "shared";
// named in the brief but under the threshold
for (const n of ["check-decide","decision-truth","ground-truth","sweep","threads","app-session","intake","classify","budgets","notices"]) {
  const t = Object.keys(tax).find((k) => k.endsWith("/" + n + ".ts") && k !== "src/application/stages/sweep.ts" || (n === "sweep" && k === "src/application/sweep.ts"));
  if (!t || cand.has(t)) continue;
  call(t, `${tax[t].feature}: ${fmt(countBy(t))}`, feat[t], "named in the brief; fewer than 4 other importing features, so it stays with its feature");
}
call("src/domain/postable.ts", fmt(countBy("src/domain/postable.ts")), "shared", "listed shared in the brief (pure helper)");

// ---- C. destinations of domain + application sources -------------------------------------------------------------------
const map = []; // entries
const add = (e) => map.push(e);
const used = new Set();
const destSrc = {}; // from -> to (sources)
for (const f of files) {
  if (isTest(f) || !isDA(f)) continue;
  const layer = layerOf(f);
  let rel = f.replace(/^src\/(domain|application)\//, "");
  const f_ = feat[f];
  let to;
  if (f_ === "shared") to = `packages/${layer}/src/shared/${rel}`;
  else if (rel.startsWith("economy/")) to = `packages/${layer}/src/economy/${rel.slice(8)}`;
  else to = `packages/${layer}/src/${f_}/${rel}`;
  destSrc[f] = to;
}
// ---- D. adapters / test / bootstrap / root sources ---------------------------------------------------------------------
const SVC_FEATURE = { credentials: "agents", datadog: "compliance", docker: "sandbox", economy: "economy", "evidence-storage": "evidence", freeze: "ship", fs: "shared", git: "shared", github: "github", graph: "graph", image: "e2e", jira: "jira", laminar: "agents", mcp: "agents", process: "shared", sentry: "compliance", settings: "projects", slack: "slack", tickets: "tickets" };
const ROUTE_FEATURE = { backlog: "tickets", board: "tasks", compliance: "compliance", design: "e2e", economy: "economy", events: "tasks", "github-area": "github", github: "github", inbox: "inbox", "jira-issues": "jira", jira: "jira", machine: "ops", mcp: "agents", ops: "ops", planner: "tickets", projects: "projects", repos: "projects", "run-files": "ops", settings: "projects", slack: "slack", tasks: "tasks", tickets: "tickets" };
const PERSIST_FEATURE = { "backlog-store": "tickets", "budget-store": "tickets", "finished-runs": "pipeline", "github-picks": "github", "idempotency-store": "ops", "inbox-store": "inbox", "job-store": "ops", "metrics-query": "economy", "pack-run-store": "agents", "planner-store": "tickets", "project-settings-store": "projects", "repo-signals": "projects", "settings-store": "projects", "slack-drafts": "slack", "slack-retention": "slack", "slack-store": "slack", "slack-workspaces": "slack", "stream-changes": "tasks", "stream-store": "tasks", "task-plan": "tasks", "task-store": "tasks", "ticket-store": "tickets" };
const featureOfDest = {}; // adapters source -> feature
const HTTP_KIT = new Set(["app", "area", "bus", "serialize", "idempotency", "if-match"]);
// importers of http root sources, to see whether a single route feature owns them
const routeFeatureOf = (f) => { const m = f.match(/^src\/adapters\/http\/routes\/([\w-]+)\.(routes|openapi|errors)\.ts$/); return m ? ROUTE_FEATURE[m[1].replace(/\.errors$/, "")] ?? (m[1] === "jira" ? "jira" : undefined) : undefined; };
const adapterReason = {};
for (const f of files) {
  if (isTest(f) || !f.startsWith("src/adapters/")) continue;
  const rel = f.slice("src/adapters/".length);
  const [svc] = rel.split("/");
  const base = path.posix.basename(rel, ".ts");
  let sub, ft = SVC_FEATURE[svc] ?? "shared";
  if (svc === "persistence") {
    if (rel.startsWith("persistence/migrations/")) { sub = rel; ft = "shared"; }
    else if (PERSIST_FEATURE[base]) { ft = PERSIST_FEATURE[base]; sub = `persistence/${ft}/${base}.ts`; }
    else { sub = rel; ft = "shared"; }
  } else if (svc === "http") {
    const m = rel.match(/^http\/routes\/(.+)\.(routes|openapi)\.ts$/);
    if (m) { ft = ROUTE_FEATURE[m[1]]; if (!ft) throw new Error("route " + m[1]); sub = `http/routes/${ft}/${path.posix.basename(rel)}`; }
    else if (rel === "http/routes/jira.errors.ts") { ft = "jira"; sub = "http/routes/jira/jira.errors.ts"; adapterReason[f] = "error helpers of the jira routes"; }
    else if (rel.startsWith("http/routes/")) { ft = "shared"; sub = rel; } // index.ts, kit.ts, preconditions.ts
    else if (rel.startsWith("http/openapi/")) { ft = "shared"; sub = rel; }
    else if (HTTP_KIT.has(base)) { ft = "shared"; sub = rel; }
    else {
      const im = [...new Set(files.filter((g) => !isTest(g) && imp[g].includes(f)).map((g) => routeFeatureOf(g) ?? "other"))];
      if (im.length === 1 && im[0] !== "other") { ft = im[0]; sub = `http/routes/${ft}/${path.posix.basename(rel)}`; adapterReason[f] = `imported only by the ${ft} route files`; }
      else { ft = "shared"; sub = rel; adapterReason[f] = `http root helper (importers: ${im.join(",") || "none"})`; }
    }
  } else sub = rel;
  featureOfDest[f] = ft;
  destSrc[f] = `packages/adapters/src/${sub}`;
}
for (const f of files) if (f.startsWith("src/test/") ) destSrc[f] = `packages/testing/src/${f.slice(9)}`;
for (const f of ["src/main.ts", "src/config.ts"]) destSrc[f] = `apps/machine/${f}`;
for (const f of files) if (f.startsWith("src/bootstrap/") && !isTest(f)) destSrc[f] = `apps/machine/${f}`;

// ---- E. tests ----------------------------------------------------------------------------------------------------------
const srcOf = (t) => {
  const b = t.replace(/\.test\.ts$/, ""), d = b.slice(0, b.lastIndexOf("/") + 1);
  let n = b.slice(d.length);
  for (;;) { if (srcSet.has(d + n + ".ts") && !isTest(d + n + ".ts")) return d + n + ".ts"; const i = n.lastIndexOf("."); if (i < 0) return null; n = n.slice(0, i); }
};
const dirOf = (p) => p.slice(0, p.lastIndexOf("/"));
const HTTP_ORPHAN = { // adapters/http scenario tests -> route feature ("" = cross-cutting, http/__tests__)
  tasks: "abort archive board budget card-fields decision design-gate escalation evidence-feedback findings gate-hold gate restore rewatch session-checks stages task-edit task-pr task-refs task-timeline task-view ticket work-order snapshot stream",
  ops: "health slots engines packs runs foreman run-files",
  tickets: "ticket-chat ticket-plan ticket-suggestion tickets",
  projects: "auto-project config proposals repos projects settings",
  github: "github github-desk github-forms", jira: "jira jira-issues", slack: "slack slack-workspaces", compliance: "compliance", economy: "economy",
  "": "openapi openapi-coverage openapi-file repo-slugs",
};
const httpFeat = {}; for (const [k, v] of Object.entries(HTTP_ORPHAN)) for (const n of v.split(" ")) httpFeat[n] = k;
const testPlacement = {};
const ownRoots = (f) => f.startsWith("src/domain/") ? "domain" : f.startsWith("src/application/") ? "application" : null;
// orphan feature by imports
function featureByImports(t) {
  const all = imp[t].filter((x) => !isTest(x) && tax[x]);
  const pick = (list) => { const m = new Map(); for (const x of list) m.set(feat[x], (m.get(feat[x]) || 0) + 1); return m; };
  let list = all.filter((x) => !hub.has(x) && feat[x] !== "shared");
  let basis = "imports minus hub files";
  if (!list.length) { list = all.filter((x) => feat[x] !== "shared"); basis = "all imports (only hub files)"; }
  if (!list.length) { list = all; basis = "all imports (all shared)"; }
  if (!list.length) return null;
  const m = pick(list); const order = FEATURES;
  const ranked = [...m].sort((a, b) => b[1] - a[1] || order.indexOf(a[0]) - order.indexOf(b[0]));
  return { feature: ranked[0][0], note: `${fmt(m)} (${basis})` };
}
const MANUAL = { // orphans the import rule cannot place, with the reason
  "src/application/evidence-publisher.test.ts": ["evidence", "source-scan test (no imports): guards evidence-publish.ts"],
  "src/application/slack-writes.test.ts": ["slack", "source-scan test (no imports): every Slack write sits behind SlackSender"],
  "src/domain/luna-ci-parity.test.ts": ["shared", "reads .github workflows; no imports. Cross-cutting, domain/shared"],
  "src/application/pool-guard.test.ts": ["TESTING", "tests src/test/pool-guard.ts"],
  "src/application/pool.test.ts": ["tickets", "pool/transaction scenario over budgets, planner, sessions (all tickets)"],
};
for (const t of files.filter(isTest)) {
  if (t === "src/compose.test.ts" || t === "src/config.test.ts") { testPlacement[t] = `apps/machine/src/__tests__/${path.posix.basename(t)}`; continue; }
  if (t.startsWith("src/bootstrap/")) { testPlacement[t] = `${dirOf("apps/machine/" + t)}/__tests__/${path.posix.basename(t)}`; continue; }
  const s = srcOf(t);
  if (s) {
    if (!destSrc[s]) throw new Error("no dest for source " + s + " of " + t);
    testPlacement[t] = `${dirOf(destSrc[s])}/__tests__/${path.posix.basename(t)}`;
    continue;
  }
  // orphans
  const name = path.posix.basename(t, ".test.ts");
  if (t.startsWith("src/adapters/http/") && !t.includes("/routes/")) {
    const h = httpFeat[name];
    if (h === undefined) {
      // test of an http root file by import: replay-feed, mcp-login
      const im = imp[t].find((x) => destSrc[x] && x.startsWith("src/adapters/http/") && !x.includes("/routes/") && !x.includes("/openapi/") && !/\/(app|bus)\.ts$/.test(x));
      if (!im) throw new Error("http orphan " + t);
      testPlacement[t] = `${dirOf(destSrc[im])}/__tests__/${name}.test.ts`;
      call(t, `imports ${short(im)}`, dirOf(destSrc[im]).replace("packages/adapters/src/", ""), "orphan http test: follows the http helper it exercises");
    } else {
      testPlacement[t] = `packages/adapters/src/http/${h ? "routes/" + h + "/" : ""}__tests__/${name}.test.ts`;
      call(t, "scenario test (route paths / imports)", h || "http/__tests__ (cross-cutting)", "http scenario test: placed by the routes it calls");
    }
    continue;
  }
  if (t.startsWith("src/adapters/")) {
    const svc = t.split("/")[2];
    const same = imp[t].filter((x) => x.startsWith(`src/adapters/${svc}/`) && !isTest(x) && destSrc[x] && !x.includes("/migrations/"));
    let dir;
    if (svc === "persistence") {
      const st = imp[t].find((x) => /persistence\/(task-store)\.ts$/.test(x));
      dir = st ? dirOf(destSrc[st]) : "packages/adapters/src/persistence";
      call(t, st ? "imports " + short(st) : "no store imported (migration / schema test)", dir.replace("packages/adapters/src/", ""), "orphan adapter test: the store it exercises, else persistence root");
    } else if (same.length) {
      const m = new Map(); for (const x of same) m.set(x, 1);
      dir = dirOf(destSrc[same[0]]);
      call(t, same.map(short).join(" "), dir.replace("packages/adapters/src/", ""), "orphan adapter test: first same-service source it imports");
    } else {
      dir = `packages/adapters/src/${svc}`;
      call(t, "no source import (reads files/Dockerfile or other service)", svc, "orphan adapter test: service root __tests__");
    }
    testPlacement[t] = `${dir}/__tests__/${name}.test.ts`;
    continue;
  }
  // domain / application orphan
  const layer = layerOf(t);
  let ftr, note;
  if (MANUAL[t]) [ftr, note] = MANUAL[t];
  else { const r = featureByImports(t); if (!r) throw new Error("cannot place " + t); ftr = r.feature; note = r.note; }
  if (ftr === "TESTING") testPlacement[t] = `packages/testing/src/__tests__/${name}.test.ts`;
  else testPlacement[t] = `packages/${layer}/src/${ftr === "shared" ? "shared" : ftr}/${t.includes("/stages/") ? "stages/" : ""}__tests__/${name}.test.ts`;
  call(t, note, ftr === "TESTING" ? "testing" : ftr, MANUAL[t] ? "orphan test, manual" : "orphan test: feature whose files it imports most (hub files ignored)");
}

// ---- F. emit -----------------------------------------------------------------------------------------------------------
const featureOfSrc = (f) => featureOfDest[f] ?? feat[f] ?? "shared";
for (const f of files.slice().sort()) {
  const from = "apps/machine/" + f;
  if (isTest(f)) {
    const to = testPlacement[f];
    const s = srcOf(f);
    let ft;
    const m = to.match(/^packages\/(?:domain|application)\/src\/([\w-]+)\//); 
    if (m) ft = m[1];
    else if (to.startsWith("packages/adapters/src/")) { const mm = to.match(/^packages\/adapters\/src\/(?:http\/routes|persistence)\/([\w-]+)\/(?!__tests__)/); ft = mm && FEATURES.includes(mm[1]) ? mm[1] : s ? featureOfSrc(s) : (to.includes("/docker/") ? "sandbox" : SVC_FEATURE[to.split("/")[3]] ?? "shared"); }
    else ft = "shared";
    if (to.startsWith("packages/adapters/src/") && !s) { const svc = f.split("/")[2]; if (SVC_FEATURE[svc] && svc !== "http" && svc !== "persistence" && !FEATURES.includes(ft)) ft = SVC_FEATURE[svc]; }
    const e = { from, to: "apps/machine/" + (to.startsWith("apps/machine/") ? to.slice(13) : "") , kind: "test", feature: ft, action: "move" };
    e.to = to;
    if (f === "src/domain/evidence-markdown.test.ts") e.reason = "tests the SPLIT file: covers both packages/domain/src/shared/sanitize/* and evidence/markdown.ts; keep as one test file in evidence/__tests__ (imports both)";
    add(e);
    continue;
  }
  const to = destSrc[f];
  if (!to) throw new Error("unmapped " + f);
  const e = { from, to, kind: f.startsWith("src/test/") ? "helper" : "src", feature: featureOfSrc(f), action: "move" };
  if (f.startsWith("src/bootstrap/") || f === "src/main.ts" || f === "src/config.ts") { e.feature = "shared"; e.reason = "composition root: stays in apps/machine (imports rewritten only)"; }
  if (f.startsWith("src/test/")) e.reason = "shared test kit -> @hardness/testing";
  if (isDA(f) && feat[f] === "shared" && !baseShared.has(f)) e.reason = "promoted to shared (see leftovers.md)";
  if (adapterReason[f]) e.reason = adapterReason[f];
  if (f.startsWith("src/adapters/persistence/") && e.feature === "shared" && !f.includes("/migrations/")) e.reason = "shared persistence kit (data-source, schemas, listen, prune)";
  if (f.startsWith("src/adapters/persistence/migrations/")) e.reason = "migrations stay at the persistence root";
  add(e);
}
// the split
const em = map.find((e) => e.from === "apps/machine/src/domain/evidence-markdown.ts");
em.action = "split"; em.to = "packages/domain/src/evidence/markdown.ts"; em.feature = "evidence";
em.parts = [
  { to: "packages/domain/src/shared/sanitize/redact.ts", feature: "shared", exports: ["SECRET_SHAPES", "redact"] },
  { to: "packages/domain/src/shared/sanitize/safe.ts", feature: "shared", exports: ["breakLinks", "safe"] },
  { to: "packages/domain/src/evidence/markdown.ts", feature: "evidence", exports: ["SECTION_START", "SECTION_END", "COMMENT_MARKER", "BODY_CAP", "SectionOptions", "renderEvidenceSection", "stripSection", "sectionOf", "mergeSection", "renderEvidenceComment"] },
];
em.reason = "SPLIT: sanitizers (redact + SECRET_SHAPES, breakLinks + safe) go to shared/sanitize so card-fields, stage-input, ground-truth, threads etc. need no dependency on evidence; safe.ts imports redact.ts; the rest stays evidence/markdown.ts. SECRET_SHAPES = TOKEN_SHAPES from runner-video findings (-> shared/findings).";
// who imports which export of evidence-markdown
const nameRe = /import\s+(?:type\s+)?\{([^}]*)\}\s*from\s*["'][^"']*evidence-markdown(?:\.js|\.ts)?["']/g;
em.importers = [];
for (const g of files) {
  if (!imp[g].includes("src/domain/evidence-markdown.ts")) continue;
  const src = fs.readFileSync(path.join(machine, g), "utf8");
  const names = new Set(); let m; nameRe.lastIndex = 0;
  while ((m = nameRe.exec(src))) for (const n of m[1].split(",")) { const nm = n.trim().replace(/^type\s+/, "").split(/\s+as\s+/)[0]; if (nm) names.add(nm); }
  const parts = new Set(); for (const n of names) for (const p of em.parts) if (p.exports.includes(n)) parts.add(p.to.replace(/^packages\/domain\/src\//, ""));
  em.importers.push({ file: "apps/machine/" + g, names: [...names], needs: [...parts] });
}
// runner-video lib
const rvImporters = {};
const rvDir = path.join(machine, "runner-video/tools");
const rvFiles = []; (function w(d) { for (const e of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, e.name); if (e.isDirectory()) { if (e.name !== "node_modules") w(p); } else if (/\.(ts|mjs|js)$/.test(e.name)) rvFiles.push(p); } })(path.join(machine, "runner-video"));
for (const lib of ["findings", "timeline"]) {
  const list = [];
  for (const p of rvFiles) { const s = fs.readFileSync(p, "utf8"); if (new RegExp(`from\\s*["'][^"']*\\b${lib}(\\.js|\\.ts)?["']`).test(s) && !p.endsWith(`lib/${lib}.ts`)) list.push(path.relative(repo, p)); }
  for (const f of files) if (imp[f].includes(`?runner-video/tools/lib/${lib}.ts`)) list.push("apps/machine/" + f);
  rvImporters[lib] = list.sort();
  add({ from: `apps/machine/runner-video/tools/lib/${lib}.ts`, to: `packages/domain/src/shared/findings/${lib}.ts`, kind: "src", feature: "shared", action: "move-shared", reason: "imported by machine domain/application AND by the runner-video container tools", importers: rvImporters[lib] });
  add({ from: `apps/machine/runner-video/tools/lib/${lib}.test.ts`, to: `packages/domain/src/shared/findings/__tests__/${lib}.test.ts`, kind: "test", feature: "shared", action: "move-shared", reason: "test of the moved lib file (extra entry, outside apps/machine/src)" });
}
map.sort((a, b) => a.from.localeCompare(b.from));
fs.writeFileSync(path.join(here, "machine-map.json"), JSON.stringify(map, null, 2) + "\n");

// ---- G. leftovers.md ---------------------------------------------------------------------------------------------------
const esc = (s) => String(s).replace(/\|/g, "\\|");
const sections = [];
const rows = (pred) => calls.filter(pred).map((r) => `| ${esc(short(r[0]).replace(/^apps\/machine\//, ""))} | ${esc(r[1])} | ${esc(r[2])} | ${esc(r[3])} |`).join("\n");
const hdr = "| file | candidates (importer counts) | chosen | rule |\n|---|---|---|---|\n";
const isOrphan = (r) => /orphan/.test(r[3]) || /scenario/.test(r[3]);
let out = `# Machine map: judgment calls\n\nGenerated by \`build-machine-map.mjs\`. Importer counts are non-test importers in domain+application, by the importer's final feature. "Hub" = a file with >= 4 other importing features.\n\n`;
out += `## Shared promotion and reassignment\n\nRules: (1) most importers wins when the owning feature has no importer, one other feature holds >= 3 and >= 2/3 of them; (2) >= 4 distinct importing features, no I/O (no node:*, adapters, config), closed under same-layer imports (shared may not import a feature) and not a stage file -> shared/.\n\n` + hdr + rows((r) => !isOrphan(r)) + "\n\n";
out += `## Orphan tests (no same-name source): ${calls.filter(isOrphan).length}\n\nPlaced by the feature whose files they import most (hub files ignored); adapters tests by the service/store they exercise; http scenario tests by the routes they call.\n\n` + hdr + rows(isOrphan) + "\n\n";
out += `## Adapters placements\n\n| file | chosen | rule |\n|---|---|---|\n`;
for (const f of Object.keys(destSrc).filter((x) => x.startsWith("src/adapters/") && (adapterReason[x] || !x.includes("/migrations/") && /persistence\/[a-z-]+\/[^_]/.test(destSrc[x]) && destSrc[x].includes("/persistence/")))) {
  out += `| ${short(f)} | ${destSrc[f].replace("packages/adapters/src/", "")} | ${adapterReason[f] ?? "single-feature store: persistence/<feature>/ (feature chosen by the store's domain: " + featureOfDest[f] + ")"} |\n`;
}
out += `
Fixed choices not in the brief: the route -> feature table (backlog, planner -> tickets; board, events -> tasks; machine, run-files -> ops; mcp -> agents; design -> e2e; repos, settings -> projects; github-area -> github); \`routes/index.ts\`, \`kit.ts\`, \`preconditions.ts\` stay at \`http/routes/\` (kit). \`jira.errors.ts\` goes with the jira routes. Persistence: \`stream-store\`, \`stream-changes\`, \`task-plan\` -> tasks; \`finished-runs\` -> pipeline; \`metrics-query\` -> economy; \`pack-run-store\` -> agents; \`repo-signals\`, \`settings-store\`, \`project-settings-store\` -> projects; \`budget-store\`, \`planner-store\`, \`backlog-store\`, \`ticket-store\` -> tickets; \`idempotency-store\`, \`job-store\` -> ops. Other adapter services keep their folder (\`docker\`, \`git\`, \`fs\`, ...); their \`feature\` field is only a label (docker -> sandbox, credentials/mcp/laminar -> agents, datadog/sentry -> compliance, settings -> projects, fs/git/process -> shared).

## Things that do not fit a layered split (the codemod or RFC must decide)

1. **Domain imports application/adapters (type-only), 9 files**: access-review, change-evidence, conversation, conversation-relation, incident-signal, jira-fields, questionnaire, ticket (all \`import type\` from application/{github,vulns,slack,conversation-enrich,datadog,sentry,jira,wiki}) and slack-runs (\`import type NameResolver\` from adapters/slack/mrkdwn). In the new layout @hardness/domain would import @hardness/application / @hardness/adapters: a cycle. The types must move down into domain (or the domain files take them as generics).
2. **Application imports adapters (value imports), 53 files**: docker/*, git/*, process/exec, fs/*, credentials/index, persistence/task-store, slack/*, evidence-storage, freeze, image, http/metrics. @hardness/application -> @hardness/adapters is a cycle (adapters import application ports). This is also why most application files with I/O cannot be shared.
3. **Application and adapters import the machine root**: application/machine-settings, pipeline, status-report import \`../config.ts\`; adapters/http/app.ts, persistence/data-source.ts import config.ts; adapters/http/openapi/full-document.ts imports bootstrap/areas; routes/machine.routes.ts imports bootstrap. config.ts must move down or the values be injected.
4. **runner-video/tools/lib/{findings,timeline}.ts**: moved to domain/shared/findings, but runner-video is a standalone npm package built into the runner image (Dockerfile + package.json); its tools import \`./lib/findings\` and the container cannot import @hardness/domain. Importers are listed per entry (\`importers\`) in machine-map.json. The two lib test files are extra entries (outside src/).
5. **Source-scanning / path-relative tests break on the move** (they walk \`SRC\` or use import.meta.dirname with ../): compose.test, bootstrap/stages.test, bootstrap/areas/inbox.test, adapters/docker/{runner-dockerfile,dockerignore,layer-scripts,luna-env}.test, adapters/http/openapi-coverage.test, adapters/git/{credential-socket,host-git}.test, application/{retro-text,pipeline-records,evidence-publisher,slack-writes}.test, domain/{reserved-kinds,luna-config,luna-ci-parity}.test. Each also gains one directory level (\`__tests__/\`). evidence-publisher.test and slack-writes.test scan the whole src tree and need a multi-package scan.
6. **Non-.ts files next to sources** (not in the map): adapters/git/credential-helper.mjs, adapters/datadog/fixtures/*.json, adapters/sentry/fixtures/issues.json. They must move with their service (tests reference them relatively; after the move the tests sit in __tests__/, so \`../fixtures\` paths change).
7. **evidence-markdown split**: \`domain/evidence-markdown.test.ts\` goes to evidence/__tests__ and imports from both parts. Shared files that import evidence-markdown (card-fields, ...) use only sanitizers (checked); \`importers\` in the entry lists the needed part for every importer.
8. **Bootstrap, main.ts, config.ts**: map entries with from == to (kept). Their tests move to bootstrap/__tests__ and bootstrap/areas/__tests__.
9. **Stage files are never promoted to shared** (check-decide has 5 importing features but stays in verify/stages).
`;
fs.writeFileSync(path.join(here, "leftovers.md"), out);
console.log(`machine-map.json: ${map.length} entries, judgment calls: ${calls.length}`);
