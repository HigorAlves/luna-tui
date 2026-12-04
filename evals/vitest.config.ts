import { baseConfig } from "@hardness/vitest-config/base";
import { configDefaults, mergeConfig } from "vitest/config";

// Run folders (evals/.runs) hold the fixtures' own test files, copied for each case, and a case's files/ holds the tests its repo.json
// writes into that repo: they are the agent's, never this package's tests.
export default mergeConfig(baseConfig, { test: { exclude: [...configDefaults.exclude, ".runs/**", "*/cases/*/files/**"] } });
