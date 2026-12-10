import type { NextConfig } from "next"

const nextConfig: NextConfig = {
  // Docker self-host (phase 5) runs the standalone server.
  output: "standalone",
  // @hardness/ui ships TypeScript source.
  transpilePackages: ["@hardness/ui"],
  allowedDevOrigins: ["127.0.0.1"],
  turbopack: {
    rules: {
      "*.css": { loaders: ["@tailwindcss/turbopack"], as: "*.css" },
    },
  },
}

export default nextConfig
