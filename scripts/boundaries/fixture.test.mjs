// Proves each boundary rule catches a violation and passes a clean import, on a fake mini tree
// (scripts/boundaries/fixture). Run: pnpm boundaries:fixture
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const here = import.meta.dirname;
const root = resolve(here, "../..");
const tmp = mkdtempSync(join(tmpdir(), "boundaries-fixture-"));
cpSync(join(here, "fixture"), tmp, { recursive: true });
for (const name of ["@anthropic-ai/claude-agent-sdk", "@anthropic-ai/sdk", "@typesafe-ai/sdk", "eve"]) {
  const dir = join(tmp, "node_modules", name);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "package.json"), JSON.stringify({ name, type: "module", main: "index.js" }));
  writeFileSync(join(dir, "index.js"), "export {};\n");
}

let out;
try {
  out = execFileSync(join(root, "node_modules/.bin/depcruise"), ["packages", "apps", "--config", join(root, ".dependency-cruiser.cjs"), "--output-type", "json", "--no-cache"], {
    cwd: tmp,
    encoding: "utf8",
    maxBuffer: 1 << 26,
    env: { ...process.env, BOUNDARIES_TSCONFIG: "tsconfig.json" },
  });
} catch (error) {
  out = error.stdout; // depcruise exits non-zero on error-severity violations
}
rmSync(tmp, { recursive: true, force: true });

const found = new Map();
for (const v of JSON.parse(out).summary.violations) {
  const rules = found.get(v.from) ?? new Set();
  rules.add(v.rule.name);
  found.set(v.from, rules);
}

const expected = {
  "packages/domain/src/d/up.ts": ["domain-imports-inward-only"],
  "packages/domain/src/d/video.ts": ["domain-imports-inward-only"],
  "packages/domain/src/a/index.ts": ["no-circular-between-features"],
  "packages/application/src/x/up.ts": ["application-imports-inward-only"],
  "packages/application/src/pipeline/close-task.ts": ["retro-modules-stay-apart"],
  "apps/machine/src/deep.ts": ["no-deep-import"],
  "apps/machine/src/deep-contracts.ts": ["no-deep-import-contracts"],
  "apps/machine/src/testing-misuse.ts": ["testing-only-from-tests"],
  "apps/machine/src/sdk.ts": ["claude-sdk-only-in-claude-runtime", "eve-only-in-eve-runtime", "typesafe-sdk-only-in-jev-runtime", "no-anthropic-api-sdk"],
  "apps/factory/src/main.ts": ["factory-imports-contracts-only"],
};
const clean = [
  "packages/domain/src/shared/findings/index.ts", "packages/domain/src/d/alias.ts", "packages/application/src/x/ok.ts", "packages/application/src/pipeline/retro-outputs.ts",
  "packages/adapters/src/gh/ok.ts", "apps/machine/src/ok.ts", "apps/machine/src/__tests__/testing-ok.test.ts",
  "apps/factory/src/runtimes/claude/ok.ts", "apps/factory/src/runtimes/eve/ok.ts", "apps/factory/src/runtimes/jev/ok.ts",
];

let failed = 0;
const check = (ok, label) => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}`);
  if (!ok) failed++;
};
for (const [file, rules] of Object.entries(expected)) {
  const got = [...(found.get(file) ?? [])].sort();
  const ok = JSON.stringify(got) === JSON.stringify([...rules].sort());
  check(ok, `${file} -> ${rules.join(", ")}${ok ? "" : ` (got [${got}])`}`);
}
for (const file of clean) check(!found.has(file), `${file} is clean${found.has(file) ? ` (got [${[...found.get(file)]}])` : ""}`);
for (const file of found.keys()) if (!(file in expected) && file !== "packages/domain/src/b/index.ts") check(false, `unexpected violation in ${file}: ${[...found.get(file)]}`);
process.exit(failed ? 1 : 0);
