import { type UserConfig, defineConfig } from "tsdown";

/** A workspace package: ESM, declarations from isolatedDeclarations, exports generated into package.json. */
export const library = (overrides: UserConfig = {}) =>
  defineConfig({
    entry: ["src/index.ts"],
    format: "esm",
    platform: "node",
    target: "node24",
    dts: true,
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
