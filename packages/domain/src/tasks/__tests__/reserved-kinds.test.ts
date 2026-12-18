import { readFileSync, readdirSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";

import { CONTAINER_STAGE_KINDS, finalKind, isReservedKind } from "../reserved-kinds.ts";

const REPO = join(import.meta.dirname, "..", "..", "..", "..", "..");
// RFC 0016: the machine's code is three layer packages and the app, so a scan walks every tree. A file's key is its layer and its path inside the
// package ("application/build/stages/pack-runner.ts", "bootstrap/stages.ts"); tests (and `__tests__` folders) are left out.
const SRC_TREES: Array<[layer: string, dir: string]> = [["domain", "packages/domain/src"], ["application", "packages/application/src"], ["adapters", "packages/adapters/src"], ["testing", "packages/testing/src"], ["", "apps/machine/src"]];
function machineSources(): Array<{ file: string; key: string }> {
  const walk = (dir: string): string[] =>
    readdirSync(dir, { withFileTypes: true }).flatMap((entry) =>
      entry.isDirectory() ? (entry.name === "node_modules" || entry.name === "__tests__" ? [] : walk(join(dir, entry.name))) : entry.name.endsWith(".ts") && !entry.name.endsWith(".test.ts") ? [join(dir, entry.name)] : [],
    );
  return SRC_TREES.flatMap(([layer, dir]) => walk(join(REPO, dir)).map((file) => ({ file, key: join(layer, relative(join(REPO, dir), file)) })));
}

describe("the kinds only the machine writes", () => {
  it("takes a container's kind to the kind it would be stored under: prefixed `stage.` unless it already is", () => {
    expect(finalKind("finished")).toBe("stage.finished");
    expect(finalKind("stage.finished")).toBe("stage.finished");
    expect(finalKind("slice.red")).toBe("stage.slice.red");
  });

  it("reserves every kind that would become a row the machine itself logs, and lets the agent's ledger kinds and its notes through", () => {
    for (const kind of ["finished", "stage.finished", "started", "stage.started", "engine", "held", "reattached", "sub_container", "restarted", "retry", "stage.retry", "malformed", "pr.opened", "build.checkpoint", "ship.ready", "evidence.published", "verify.findings", "ci.status", "sandbox.egress_blocked", "stage.sandbox.egress_blocked", "guard.blocked", "stage.guard.blocked", "guard.flagged", "stage.guard.flagged", "guard.suspicious", "stage.guard.suspicious", "guard.more", "guard.skipped", "design.mcp_call", "stage.design.mcp_call", "design.run", "stage.design.run", "build.phase", "stage.build.phase", "build.writer", "stage.build.writer", "build.helper_picked", "stage.build.helper_picked", "build.helper_refused", "build.helper_started", "stage.build.helper_started", "build.helper_conflict", "build.helper_ended", "stage.build.helper_ended", "build.helper_anything", "activity", "stage.activity"]) expect(isReservedKind(kind), kind).toBe(true);
    for (const kind of ["slice.red", "slice.green", "slice.committed", "stage.slice.red", "ledger.init", "step", "note", "something.new"]) expect(isReservedKind(kind), kind).toBe(false);
  });

  it("covers every `stage.*` kind the machine's own code logs: a new one that is not on the list fails here", () => {
    const logged = new Set<string>();
    for (const { file } of machineSources()) {
      for (const match of readFileSync(file, "utf8").matchAll(/"(stage\.[a-z_.]+[a-z_])"/g)) logged.add(match[1]!);
    }
    // `stage.json` is a file name; the others are the agent's own ledger rows, which a container may write.
    const missing = [...logged].filter((kind) => kind !== "stage.json" && !CONTAINER_STAGE_KINDS.includes(kind) && !isReservedKind(kind));
    expect(missing).toEqual([]);
  });
});
