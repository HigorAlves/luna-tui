import { defineConfig } from "vitest/config";

/**
 * The settings every package's tests share; a package merges its own on top with `mergeConfig`.
 * Deliberately not `passWithNoTests`: a package whose tests stop being found must fail, not pass.
 * `resolve.tsconfigPaths` is Vite 8's native reading of the tsconfig `paths` aliases (no plugin).
 */
export const baseConfig = defineConfig({
  resolve: { tsconfigPaths: true },
  test: {},
});
