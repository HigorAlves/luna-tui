import { defineConfig } from "vitest/config";

/**
 * The settings every package's tests share; a package merges its own on top with `mergeConfig`.
 * Deliberately not `passWithNoTests`: a package whose tests stop being found must fail, not pass.
 * `resolve.tsconfigPaths` is Vite 8's native reading of the tsconfig `paths` aliases (no plugin).
 * `coverage` applies only with `--coverage` (CI passes it). A package counts its own `src`, so its own tests must cover it.
 * The floor is 90% of lines. A package below it sets its measured value in its own config, with the reason.
 */
export const baseConfig = defineConfig({
  resolve: { tsconfigPaths: true },
  test: {
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      exclude: ["**/__tests__/**", "**/*.test.ts", "**/*.d.ts", "src/persistence/migrations/**"],
      reporter: ["text-summary", "json-summary", "json"],
      reportsDirectory: "coverage",
      thresholds: { lines: 90 },
    },
  },
});
