// Boundaries for RFC 0016, written against the post-move layout:
//   packages/{domain,application,adapters}/src/<feature>/..., packages/testing, packages/contracts,
//   apps/machine, apps/factory, evals.
// Today's violations live in .dependency-cruiser-known-violations.json and may only shrink
// (scripts/boundaries/baseline.sh rewrites it).

const LOCAL = "^(packages|apps|evals)/";
const FEATURE_BARREL = "^packages/(domain|application|adapters)/src/[^/]+/index\\.ts$";

/** @type {import('dependency-cruiser').IConfiguration} */
module.exports = {
  forbidden: [
    {
      name: "domain-imports-inward-only",
      comment: "domain may import only domain and contracts (one file may reach the video tools' findings code until it moves).",
      severity: "error",
      from: { path: "^packages/domain/", pathNot: "^packages/domain/src/shared/findings/index\\.ts$" },
      to: { path: LOCAL, pathNot: ["^packages/(domain|contracts)/", "^packages/testing/"] },
    },
    {
      name: "domain-findings-exception",
      comment: "packages/domain/src/shared/findings/index.ts may add apps/machine/runner-video/tools/lib/ and nothing else outside domain and contracts.",
      severity: "error",
      from: { path: "^packages/domain/src/shared/findings/index\\.ts$" },
      to: { path: LOCAL, pathNot: ["^packages/(domain|contracts)/", "^apps/machine/runner-video/tools/lib/"] },
    },
    {
      name: "application-imports-inward-only",
      comment: "application may import only application, domain and contracts.",
      severity: "error",
      from: { path: "^packages/application/" },
      to: { path: LOCAL, pathNot: ["^packages/(application|domain|contracts)/", "^packages/testing/"] },
    },
    {
      name: "adapters-imports-inward-only",
      comment: "adapters may import adapters, application, domain and contracts.",
      severity: "error",
      from: { path: "^packages/adapters/" },
      to: { path: LOCAL, pathNot: ["^packages/(adapters|application|domain|contracts)/", "^packages/testing/"] },
    },
    {
      name: "factory-imports-contracts-only",
      comment: "apps/factory runs inside the stage image: it may import itself and contracts, plus npm.",
      severity: "error",
      from: { path: "^apps/factory/" },
      to: { path: LOCAL, pathNot: "^(apps/factory|packages/contracts)/" },
    },
    {
      name: "testing-only-from-tests",
      comment: "packages/testing is imported only from __tests__ folders and from itself (each of its files is public: it exports ./*). The layer rules let tests reach it.",
      severity: "error",
      from: { pathNot: ["^packages/testing/", "(^|/)__tests__/"] },
      to: { path: "^packages/testing/" },
    },
    {
      name: "no-deep-import",
      comment: "From outside a package, import its feature barrel (packages/<p>/src/<feature>/index.ts); contracts only through its root index or models.",
      severity: "error",
      from: { path: "^(packages/[^/]+|apps/[^/]+|evals)/" },
      to: {
        path: "^packages/(domain|application|adapters)/src/",
        pathNot: ["^$1/", FEATURE_BARREL],
      },
    },
    {
      name: "no-deep-import-contracts",
      comment: "contracts is imported through its root index (or models), not by file.",
      severity: "error",
      from: { path: "^(packages/(?!contracts/)[^/]+|apps/[^/]+|evals)/" },
      to: { path: "^packages/contracts/", pathNot: "^packages/contracts/src/(index|models)\\.ts$" },
    },
    {
      name: "no-circular-between-features",
      comment: "A cycle may not cross a feature folder inside a package.",
      severity: "error",
      from: { path: "^packages/([^/]+)/src/([^/]+)/" },
      to: { circular: true, pathNot: "^packages/$1/src/$2/" },
    },
    {
      name: "no-circular-between-packages",
      comment: "A cycle may not cross packages or apps.",
      severity: "error",
      from: { path: "^(packages/[^/]+|apps/[^/]+|evals)/" },
      to: { circular: true, pathNot: "^$1/" },
    },
    {
      name: "retro-modules-stay-apart",
      comment: "close-task.ts and retro-outputs.ts take what they share from retro-text.ts; neither imports the other.",
      severity: "error",
      from: { path: "^packages/application/src/pipeline/(close-task|retro-outputs)\\.ts$" },
      to: { path: "^packages/application/src/pipeline/(close-task|retro-outputs)\\.ts$", pathNot: "^packages/application/src/pipeline/$1\\.ts$" },
    },
    {
      name: "claude-sdk-only-in-claude-runtime",
      comment: "CLAUDE.md: Claude models run only through the Agent SDK, inside apps/factory/src/runtimes/claude/.",
      severity: "error",
      from: { pathNot: "^apps/factory/src/runtimes/claude/" },
      to: { path: "node_modules/@anthropic-ai/claude-agent-sdk(/|$)" },
    },
    {
      name: "eve-only-in-eve-runtime",
      comment: "CLAUDE.md: eve is imported only inside apps/factory/src/runtimes/eve/.",
      severity: "error",
      from: { pathNot: "^apps/factory/src/runtimes/eve/" },
      to: { path: "node_modules/eve(/|$)" },
    },
    {
      name: "typesafe-sdk-only-in-jev-runtime",
      comment: "CLAUDE.md: Jev runs only in apps/factory/src/runtimes/jev/.",
      severity: "error",
      from: { pathNot: "^apps/factory/src/runtimes/jev/" },
      to: { path: "node_modules/@typesafe-ai/sdk(/|$)" },
    },
    {
      name: "no-anthropic-api-sdk",
      comment: "CLAUDE.md: never @anthropic-ai/sdk or eve/models/anthropic.",
      severity: "error",
      from: {},
      to: { path: ["node_modules/@anthropic-ai/sdk(/|$)", "node_modules/eve/.*models/anthropic"] },
    },
  ],
  required: [
    {
      name: "close-task-takes-helpers-from-retro-text",
      comment: "close-task.ts reads the retro's shared helpers from retro-text.ts, not from retro-outputs.ts.",
      severity: "error",
      module: { path: "^packages/application/src/pipeline/close-task\\.ts$" },
      to: { path: "^packages/application/src/pipeline/retro-text\\.ts$" },
    },
  ],
  options: {
    doNotFollow: { path: "node_modules" },
    exclude: { path: ["(^|/)dist/", "(^|/)\\.next/", "^scripts/boundaries/fixture/"] },
    tsPreCompilationDeps: true,
    tsConfig: { fileName: process.env.BOUNDARIES_TSCONFIG || "scripts/boundaries/tsconfig.json" },
    enhancedResolveOptions: {
      exportsFields: ["exports"],
      conditionNames: ["development", "import", "node", "default"],
      extensions: [".ts", ".tsx", ".mts", ".js", ".mjs", ".json"],
    },
    skipAnalysisNotInRules: false,
    reporterOptions: { text: { highlightFocused: true } },
  },
};
