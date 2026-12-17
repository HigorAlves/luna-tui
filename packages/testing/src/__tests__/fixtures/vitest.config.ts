import { baseConfig } from "@hardness/vitest-config/base";
import { defineConfig, mergeConfig } from "vitest/config";

// Runs only by openapi-conformance.test.ts, which starts vitest on this folder with the real setup file.
export default mergeConfig(
  baseConfig,
  defineConfig({
    test: {
      include: [`${import.meta.dirname}/${process.env.CONFORMANCE_FIXTURE}.fixture.ts`],
      setupFiles: [`${import.meta.dirname}/../../openapi-conformance.ts`],
    },
  }),
);
