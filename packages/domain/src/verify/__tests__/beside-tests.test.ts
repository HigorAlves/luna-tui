import { describe, expect, it } from "vitest";

import { reviewerTestFiles } from "../beside-tests.ts";

describe("reviewerTestFiles", () => {
  it("names the added and changed test files", () => {
    expect(reviewerTestFiles("A\tsrc/a.test.ts\nM\ttests/b_test.go\nA\tsrc/test_c.py")).toEqual(["src/a.test.ts", "tests/b_test.go", "src/test_c.py"]);
  });

  it("answers null (run the check whole) for anything a test file's answer may depend on", () => {
    for (const line of ["D\tsrc/a.test.ts", "R90\tsrc/a.test.ts\tsrc/b.test.ts", "C100\tsrc/a.test.ts\tsrc/b.test.ts", "M\tsrc/__snapshots__/a.test.ts.snap", "A\ttests/helpers/db.ts", "M\ttest/fixtures/x.test.ts", "M\tsrc/a.test.ts.snap", "M\ttestdata/in.json", "M\tsrc/conftest.py"]) {
      expect(reviewerTestFiles(`A\tsrc/ok.test.ts\n${line}`), line).toBeNull();
    }
  });

  it("keeps the files under the check's folder, relative to it", () => {
    expect(reviewerTestFiles("A\tweb/src/a.test.ts\nA\tapi/b.test.ts", "web")).toEqual(["src/a.test.ts"]);
    expect(reviewerTestFiles("A\tapi/b.test.ts", "web/")).toEqual([]);
    expect(reviewerTestFiles("A\tsrc/a.test.ts", ".")).toEqual(["src/a.test.ts"]);
  });

  it("answers null when the repository has services, whatever the files: shared state in a service is not seen by a narrowed run", () => {
    expect(reviewerTestFiles("A\tsrc/a.test.ts", undefined, true)).toBeNull();
    expect(reviewerTestFiles("A\tapi/b.test.ts", "web", true)).toBeNull();
    expect(reviewerTestFiles("", undefined, true)).toEqual([]);
  });

  it("answers an empty list when the commit holds no change", () => {
    expect(reviewerTestFiles("")).toEqual([]);
  });
});
