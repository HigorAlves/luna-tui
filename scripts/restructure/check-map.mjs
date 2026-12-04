#!/usr/bin/env node
// Usage: node scripts/restructure/check-map.mjs <map.json> [repoRoot]
// Verifies a restructure map: every .ts under each `<pkg>/src` root named by the map's `from` paths appears exactly once as `from`;
// every `from` exists; no two entries (or split parts) share a `to`; every test's `to` dir ends in /__tests__; features / kinds / actions are valid.
import fs from "node:fs";
import path from "node:path";

const FEATURES = new Set(["tasks","pipeline","planning","build","verify","review","ship","evidence","e2e","sandbox","agents","economy","graph","projects","github","jira","tickets","slack","inbox","compliance","ops","shared"]);
const KINDS = new Set(["src", "test", "helper", "fixture", "json"]);
const ACTIONS = new Set(["move", "split", "move-shared", "keep"]);
// The 22 feature names bind only the machine map; contracts and factory have their own folders.
const MACHINE = (e) => e.from?.startsWith("apps/machine/src/");
const mapPath = process.argv[2];
if (!mapPath) { console.error("usage: check-map.mjs <map.json> [repoRoot]"); process.exit(2); }
const repo = path.resolve(process.argv[3] ?? path.resolve(import.meta.dirname, "../.."));
const map = JSON.parse(fs.readFileSync(path.resolve(mapPath), "utf8"));
const errors = [];
const err = (m) => errors.push(m);
if (!Array.isArray(map)) { console.error("map must be an array"); process.exit(2); }

import { execFileSync } from "node:child_process";
const tracked = (d) => execFileSync("git", ["ls-files", "--", d], { cwd: repo, encoding: "utf8" }).split("\n").filter((f) => /\.tsx?$/.test(f));
const walk = (d) => fs.existsSync(d) ? fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => e.name === "node_modules" ? [] : e.isDirectory() ? walk(path.join(d, e.name)) : /\.tsx?$/.test(e.name) ? [path.join(d, e.name)] : []) : [];

// from: exactly once, exists
const seenFrom = new Map();
for (const e of map) {
  if (!e.from || !e.to) { err(`entry without from/to: ${JSON.stringify(e)}`); continue; }
  seenFrom.set(e.from, (seenFrom.get(e.from) || 0) + 1);
  if (!fs.existsSync(path.join(repo, e.from))) err(`from does not exist: ${e.from}`);
}
for (const [f, n] of seenFrom) if (n > 1) err(`from appears ${n} times: ${f}`);

// coverage: every .ts under each src root named by the map
const roots = new Set();
for (const e of map) { const m = e.from?.match(/^(.*?\/src)\//); if (m) roots.add(m[1]); }
for (const r of roots) for (const rel of tracked(r)) if (!seenFrom.has(rel)) err(`not in map: ${rel}`);

// to: unique (including split parts)
const toSeen = new Map();
const claim = (to, who) => { if (toSeen.has(to)) err(`duplicate to ${to}: ${toSeen.get(to)} and ${who}`); else toSeen.set(to, who); };
for (const e of map) {
  if (e.action === "split") { if (!Array.isArray(e.parts) || e.parts.length < 2) err(`split without parts: ${e.from}`); else for (const p of e.parts) claim(p.to, `${e.from} (part)`); }
  else claim(e.to, e.from);
}
for (const e of map) {
  if (!KINDS.has(e.kind)) err(`bad kind "${e.kind}": ${e.from}`);
  if (!ACTIONS.has(e.action)) err(`bad action "${e.action}": ${e.from}`);
  if (e.action === "keep" && e.from !== e.to) err(`keep but from != to: ${e.from} -> ${e.to}`);
  if (MACHINE(e) && !FEATURES.has(e.feature)) err(`bad feature "${e.feature}": ${e.from}`);
  if (!e.feature) err(`no feature: ${e.from}`);
  for (const p of e.parts ?? []) if (!FEATURES.has(p.feature)) err(`bad feature "${p.feature}" in part ${p.to}`);
  const inTests = /(^|\/)__tests__\//.test(e.to);
  const outsideSrc = !/\/src\//.test(e.from);
  if (e.kind === "test" && !inTests && !(e.action === "keep" && outsideSrc)) err(`test not in __tests__: ${e.from} -> ${e.to}`);
  if ((e.kind === "src" || e.kind === "helper") && inTests) err(`source under __tests__: ${e.from} -> ${e.to}`);
  if (e.kind === "test" && !/\.test\.ts$/.test(e.to)) err(`test without .test.ts: ${e.to}`);
  if (e.to !== path.posix.normalize(e.to) || e.to.startsWith("/")) err(`bad path: ${e.to}`);
}
if (errors.length) { console.error(`FAIL: ${errors.length} problem(s) in ${mapPath}\n` + errors.map((x) => "  " + x).join("\n")); process.exit(1); }
console.log(`OK: ${map.length} entries, ${roots.size} src root(s) [${[...roots].join(", ")}], ${toSeen.size} unique destinations`);
