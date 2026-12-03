import { describe, expect, it } from "vitest";

import { isSafeBranch } from "../github.ts";

describe("isSafeBranch", () => {
  it("takes the names people use", () => {
    for (const name of ["main", "feat/x", "fix/#12", "a+b", "fix/ação", "dependabot/npm_and_yarn/@types/node-1.2.3", "release-1.0", "a{b}", "it's"]) expect(isSafeBranch(name), name).toBe(true);
  });

  it("refuses what git would read as something else", () => {
    const bad = ["", "-f", "--mirror", "/a", "a b", "a\tb", "a\nb", "a\u0001", "a\u007f", "a b", "a~1", "a^", "a:b", "a?", "a*", "a[1]", "a\\b", "a..b", "a@{1}", "a//b", "a/", "a.", "x.lock", "@", "+main", "x".repeat(256)];
    for (const name of bad) expect(isSafeBranch(name), JSON.stringify(name)).toBe(false);
  });
});
