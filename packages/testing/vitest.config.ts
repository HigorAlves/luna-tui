import { baseConfig } from "@hardness/vitest-config/base";
import { defineConfig, mergeConfig } from "vitest/config";

export default mergeConfig(
  baseConfig,
  defineConfig({
    test: {
      // Tests share this package's Postgres database (freshTestDatabase() drops and recreates its schema in each file's beforeAll): serialize the files.
      fileParallelism: false,
      // Its own database, so packages that run database tests never share one.
      env: { TEST_DB_SUFFIX: "testing" },
      // These are helpers for the other packages' tests: those tests use them, and this package's own tests cover little of them. No floor here.
      coverage: { thresholds: { lines: 0 } },
    },
  }),
);
