import { describe, expect, it } from "vitest";

import { sourceFilesChanged } from "../reviewer-edits.ts";

describe("the files a reviewer changed that are not tests", () => {
  it("names none when the reviewer only added or changed test files", () => {
    expect(sourceFilesChanged("A\tsrc/__tests__/a.test.ts\nM\ttests/b.py\nA\tpkg/c_test.go\nM\tpkg/FooTests.swift")).toEqual([]);
  });

  it("names a source file, a config file and a deleted one, whatever the language", () => {
    expect(sourceFilesChanged("M\tsrc/a.ts\nA\tsrc/__tests__/a.test.ts\nD\tlib/x.rb\nM\tpackage.json")).toEqual(["src/a.ts", "lib/x.rb", "package.json"]);
  });

  it("reads both paths of a rename: a test moved to a source path is a source change", () => {
    expect(sourceFilesChanged("R100\ttests/a.test.ts\tsrc/a.ts\nR090\tsrc/old.ts\ttests/new.test.ts")).toEqual(["src/a.ts", "src/old.ts"]);
  });

  it.each(["src/__fixtures__/user.json", "src/__mocks__/db.ts", "src/__snapshots__/a.snap", "fixtures/seed.sql", "pkg/testdata/in.txt", "e2e/login.ts", "app/Tests/Helper.php"])("accepts the test support file %s", (path) => {
    expect(sourceFilesChanged(`A\t${path}`)).toEqual([]);
  });

  it("does not take a source file whose name only contains such a word", () => {
    expect(sourceFilesChanged("M\tsrc/fixtures-loader.ts\nM\tsrc/e2e-config.ts")).toEqual(["src/fixtures-loader.ts", "src/e2e-config.ts"]);
  });

  it("names nothing for an empty diff", () => {
    expect(sourceFilesChanged("")).toEqual([]);
  });
});
