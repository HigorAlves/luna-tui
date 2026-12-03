import { describe, expect, it } from "vitest";

import { touchesChange } from "../base-rerun.ts";

describe("whether a failing test file is one the change touches", () => {
  const changed = ["packages/app/src/clone.ts", "packages/app/src/clone.test.ts", "docs/readme.md"];

  it("is true for a file the change names, as the check prints it (relative to the check's folder) or as the repository does", () => {
    expect(touchesChange("packages/app/src/clone.test.ts", changed)).toBe(true);
    expect(touchesChange("src/clone.test.ts", changed, "packages/app")).toBe(true);
  });

  it("is true for a file under a turbo package prefix when a changed path ends with it (a same-named file in another package is as likely the change's as not)", () => {
    expect(touchesChange("@scope/app:src/clone.test.ts", changed)).toBe(true);
  });

  it("is false for a file nothing the change names reaches", () => {
    expect(touchesChange("src/boot.test.ts", changed, "packages/app")).toBe(false);
    expect(touchesChange("@scope/app:src/boot.test.ts", changed)).toBe(false);
  });

  it("is true when the change's files are unknown: a file that cannot be placed is treated as the change's", () => {
    expect(touchesChange("src/boot.test.ts", null)).toBe(true);
  });

  it("does not take a path that merely ends with the same letters for the same file", () => {
    expect(touchesChange("clone.test.ts", ["packages/app/src/preclone.test.ts"])).toBe(false);
  });
});
