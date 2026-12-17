import { describe, expect, it } from "vitest";

import { isBranchName } from "../git-names.ts";

describe("isBranchName", () => {
  it("accepts the names a team uses", () => {
    for (const name of ["main", "feat/add-login", "release/1.2.x", "user_1/fix.typo", "9-first"]) expect(isBranchName(name), name).toBe(true);
  });

  it("refuses a name that starts like a git option", () => {
    for (const name of ["-D", "--upload-pack=x", "-main"]) expect(isBranchName(name), name).toBe(false);
  });

  it("refuses a name that starts with a dot or a slash", () => {
    for (const name of [".hidden", "/abs", "./up"]) expect(isBranchName(name), name).toBe(false);
  });

  it("refuses a parent-folder step, an empty part and a trailing slash", () => {
    for (const name of ["a/../b", "a..b", "a//b", "a/"]) expect(isBranchName(name), name).toBe(false);
  });

  it("refuses a name that ends like a ref lock file", () => {
    expect(isBranchName("feat/x.lock")).toBe(false);
    expect(isBranchName("feat/x.locked")).toBe(true);
  });

  it("refuses an empty name, a space, a control character and a shell character", () => {
    for (const name of ["", "a b", "a\tb", "a\nb", "a\u0000b", "a;rm", "a$(x)", "a~1", "a:b", "a\\b"]) expect(isBranchName(name), JSON.stringify(name)).toBe(false);
  });
});
