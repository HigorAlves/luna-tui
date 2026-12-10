import { baseConfig } from "@hardness/vitest-config/base"
import { defineConfig, mergeConfig } from "vitest/config"

export default mergeConfig(
  baseConfig,
  defineConfig({
    test: { environment: "jsdom", include: ["src/**/__tests__/**/*.test.{ts,tsx}"] },
  }),
)
