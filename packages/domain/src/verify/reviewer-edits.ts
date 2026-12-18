import { isTestFile } from "@domain/graph/graph-impact.ts";
import { looksLikeTestPath } from "@domain/shared/locked-files.ts";

// Support files that sit beside the tests, in any language: fixtures, mocks, snapshots, Go's testdata, end-to-end suites.
export const SUPPORT_DIR = /(^|\/)(__fixtures__|__mocks__|__snapshots__|fixtures?|testdata|e2e)\//i;

/** The paths of a `git diff --name-status` that are not test files: what the reviewer changed beyond tests. Both paths of a rename count. */
export function sourceFilesChanged(nameStatus: string): string[] {
  const found: string[] = [];
  for (const line of nameStatus.split("\n")) {
    if (!line.trim()) continue;
    const [, ...paths] = line.split("\t");
    for (const path of paths) if (path && !isTestFile(path) && !SUPPORT_DIR.test(path) && !looksLikeTestPath(path)) found.push(path);
  }
  return found;
}
