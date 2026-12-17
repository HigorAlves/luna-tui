import { describe, expect, it } from "vitest";

import { testDatabaseName, withWorkerDatabase } from "../database.ts";

describe("testDatabaseName", () => {
  it("joins the base, the package suffix, the run and the worker", () => {
    expect(testDatabaseName("hardness_test", { suffix: "application", run: "s1", worker: "3" })).toBe("hardness_test_application_s1_3");
  });

  it("leaves out the parts that are not set", () => {
    expect(testDatabaseName("hardness_test", { suffix: "adapters" })).toBe("hardness_test_adapters");
    expect(testDatabaseName("hardness_test", { suffix: "adapters", worker: "2" })).toBe("hardness_test_adapters_2");
    expect(testDatabaseName("hardness_test", {})).toBe("hardness_test");
  });

  it("gives two workers, two runs and two packages three different names", () => {
    const names = [
      testDatabaseName("t", { suffix: "a", run: "r", worker: "1" }),
      testDatabaseName("t", { suffix: "a", run: "r", worker: "2" }),
      testDatabaseName("t", { suffix: "a", run: "q", worker: "1" }),
      testDatabaseName("t", { suffix: "b", run: "r", worker: "1" }),
    ];
    expect(new Set(names).size).toBe(4);
  });

  it("keeps the name a valid identifier: lower case, digits and underscores", () => {
    expect(testDatabaseName("t", { run: "My-Run.1" })).toBe("t_my_run_1");
  });

  it("keeps a long name under 63 characters, and two long names that differ at the end stay different", () => {
    const long = "x".repeat(70);
    const a = testDatabaseName(long, { suffix: "application", worker: "1" });
    const b = testDatabaseName(long, { suffix: "application", worker: "2" });
    expect(a.length).toBeLessThanOrEqual(63);
    expect(b.length).toBeLessThanOrEqual(63);
    expect(a).not.toBe(b);
  });
});

describe("withWorkerDatabase", () => {
  it("changes only the database of the URL", () => {
    expect(withWorkerDatabase("postgres://u:p@127.0.0.1:5433/hardness_test", { suffix: "machine", worker: "4" })).toBe("postgres://u:p@127.0.0.1:5433/hardness_test_machine_4");
  });

  it("returns the URL as it is when nothing is set", () => {
    expect(withWorkerDatabase("postgres://u:p@127.0.0.1:5433/hardness_test", {})).toBe("postgres://u:p@127.0.0.1:5433/hardness_test");
  });
});
