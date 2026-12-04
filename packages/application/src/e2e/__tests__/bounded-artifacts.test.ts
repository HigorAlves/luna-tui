import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { boundedArtifacts } from "../bounded-artifacts.ts";

describe("the artifacts of a run", () => {
  it("keeps only plain-named regular files in the run's folder, and drops a link, a directory, a path and a missing file", async () => {
    const dir = mkdtempSync(join(tmpdir(), "qa-"));
    writeFileSync(join(dir, "shot.png"), "x");
    mkdirSync(join(dir, "folder"));
    symlinkSync("/etc/hosts", join(dir, "link.png"));
    expect(await boundedArtifacts(["shot.png", "folder", "link.png", "../etc/passwd", "sub/shot.png", "gone.png"], dir)).toEqual(["shot.png"]);
  });

  it("drops everything when the run has no folder", async () => {
    expect(await boundedArtifacts(["shot.png"], null)).toEqual([]);
  });
});
