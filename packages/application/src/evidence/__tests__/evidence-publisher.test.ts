// One publisher: the pack check, the head check and the media gate live in `publishAndReady`. A fourth path that calls the storage
// or the GitHub publish directly would skip them, so no source file outside `evidence-publish.ts` may.
import { readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const REPO = join(import.meta.dirname, "..", "..", "..", "..", "..");
// RFC 0016: the machine's code is three layer packages and the app, so a scan walks every tree. A file's key is its layer and its path inside the
// package ("application/slack/slack-send.ts", "bootstrap/stages.ts"); tests (and `__tests__` folders) are left out.
const SRC_TREES: Array<[layer: string, dir: string]> = [["domain", "packages/domain/src"], ["application", "packages/application/src"], ["adapters", "packages/adapters/src"], ["testing", "packages/testing/src"], ["", "apps/machine/src"]];
function machineSources(): Array<{ file: string; key: string }> {
  const walk = (dir: string): string[] =>
    readdirSync(dir, { withFileTypes: true }).flatMap((entry) =>
      entry.isDirectory() ? (entry.name === "node_modules" || entry.name === "__tests__" ? [] : walk(join(dir, entry.name))) : entry.name.endsWith(".ts") && !entry.name.endsWith(".test.ts") ? [join(dir, entry.name)] : [],
    );
  return SRC_TREES.flatMap(([layer, dir]) => walk(join(REPO, dir)).map((file) => ({ file, key: join(layer, relative(join(REPO, dir), file)) })));
}
const ALLOWED = new Set(["application/evidence/evidence-publish.ts", "domain/evidence/markdown.ts"]);
// A call of the publish function (`publish({ github` or `deps.publish(`), the storage's `put`, the storage constructors, the Evidence section's writers.
const FORBIDDEN: Array<[string, RegExp]> = [
  ["publishEvidence", /\bpublishEvidence\b/],
  ["a call of publish", /(?:^|[^.\w])publish\(\s*\{\s*github|\b(?:deps|evidence)\.publish\(/],
  ["a storage put", /\bstorage\.put\(|\.put\(\{\s*slug/],
  ["a storage constructor", /\b(?:releaseAssetStorage|localStorage)\(/],
  ["the Evidence section's merge", /\bmergeSection\(/],
];


describe("the Evidence Pack has one publisher", () => {
  it("no source file outside evidence-publish.ts and the storage adapters publishes a pack itself", () => {
    const hits: string[] = [];
    for (const { file, key: rel } of machineSources()) {
      if (ALLOWED.has(rel) || rel.startsWith("adapters/evidence-storage/") || rel === "application/evidence/evidence-storage.ts" || rel === "application/shared/ports/evidence-storage.ts") continue;
      const text = readFileSync(file, "utf8").replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*\/\/.*$/gm, "");
      for (const [what, re] of FORBIDDEN) if (re.test(text)) hits.push(`${rel}: ${what}`);
    }
    expect(hits).toEqual([]);
  });

  it("the scan itself sees a call it should refuse", () => {
    const [, re] = FORBIDDEN[1]!;
    expect(re.test("const done = await publish({ github: deps.github, slug })")).toBe(true);
    expect(re.test("const x = await deps.publish(input)")).toBe(true);
    expect(re.test("this.bus.publish(message)")).toBe(false);
  });
});
