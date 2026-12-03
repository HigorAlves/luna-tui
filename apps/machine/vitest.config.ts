import { baseConfig } from "@hardness/vitest-config/base";
import { defineConfig, mergeConfig } from "vitest/config";

export default mergeConfig(
  baseConfig,
  defineConfig({
    test: {
      // Tests share this package's Postgres database (freshTestDatabase() drops and recreates its schema in each file's beforeAll): serialize the files.
      fileParallelism: false,
      // Its own database, so packages that run database tests never share one.
      env: { TEST_DB_SUFFIX: "machine" },
      // Every answer the tests see is held to GET /openapi.json (packages/testing/src/openapi-conformance.ts).
      setupFiles: ["../../packages/testing/src/openapi-conformance.ts"],
    },
  }),
);
