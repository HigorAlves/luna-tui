import { baseConfig } from "@hardness/vitest-config/base";
import { defineConfig, mergeConfig } from "vitest/config";

export default mergeConfig(
  baseConfig,
  defineConfig({
    test: {
      // Test files run side by side. Each vitest worker has its own database (`<base>_<suffix>[_<TEST_DB_RUN>]_<worker>`, see packages/testing/src/database.ts), so freshTestDatabase() in one file never drops the schema of another.
      maxWorkers: 4,
      // Four workers and Postgres share the CPUs: the 5 s default ended two database tests on a loaded machine.
      testTimeout: 15_000,
      // Measured 61.9% when the gate came: the bootstrap wiring and the runner entry points have few tests of their own. The floor stops a fall; raise it with each test added, up to the 90 of the other packages.
      coverage: { thresholds: { lines: 61 } },
      // Its own database, so packages that run database tests never share one.
      env: { TEST_DB_SUFFIX: "machine" },
      // Every answer the tests see is held to GET /openapi.json (packages/testing/src/openapi-conformance.ts).
      setupFiles: ["../../packages/testing/src/openapi-conformance.ts"],
    },
  }),
);
