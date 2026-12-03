import { existsSync } from "node:fs";
import { type UserConfig, defineConfig } from "tsdown";

/**
 * A workspace package: ESM, no declarations yet, exports generated into package.json.
 * Entries are every `src/<feature>/index.ts` barrel, plus `src/index.ts` when the package has one.
 */
export const library = (overrides: UserConfig = {}) =>
  defineConfig({
    entry: ["src/*/index.ts", ...(existsSync("src/index.ts") ? ["src/index.ts"] : [])],
    format: "esm",
    platform: "node",
    target: "node24",
    dts: false,
    sourcemap: true,
    clean: true,
    exports: { devExports: "development" },
    ...overrides,
  });

/** An app: one bundled ESM entry; workspace packages are bundled in, npm dependencies stay external. */
export const app = (overrides: UserConfig = {}) =>
  defineConfig({
    entry: ["src/main.ts"],
    format: "esm",
    platform: "node",
    target: "node24",
    dts: false,
    sourcemap: true,
    clean: true,
    deps: { alwaysBundle: [/^@hardness\//] },
    ...overrides,
  });
