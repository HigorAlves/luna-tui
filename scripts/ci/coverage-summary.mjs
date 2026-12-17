#!/usr/bin/env node
// Prints the line coverage of each package as a Markdown table, for the CI job summary.
// Reads the `coverage/coverage-summary.json` that `vitest run --coverage` leaves in a package.
// The floor itself is in each package's vitest config: vitest fails the package under it.
//
//   node scripts/ci/coverage-summary.mjs >> "$GITHUB_STEP_SUMMARY"
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(fileURLToPath(import.meta.url), '../../..');
const folders = ['packages', 'apps'].flatMap((group) => readdirSync(join(root, group)).map((name) => join(group, name))).concat('evals');

export function rows(read = (folder) => {
  const file = join(root, folder, 'coverage', 'coverage-summary.json');
  return existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')).total.lines : null;
}) {
  return folders.map((folder) => [folder, read(folder)]).filter(([, lines]) => lines !== null);
}

export function table(found) {
  if (found.length === 0) return 'No coverage report found: run the tests with `--coverage` first.';
  const lines = found.map(([folder, { pct, covered, total }]) => `| \`${folder}\` | ${pct}% | ${covered} of ${total} |`);
  return ['| Package | Lines covered | Lines |', '|---|---|---|', ...lines].join('\n');
}

if (process.argv[1] === fileURLToPath(import.meta.url)) console.log(table(rows()));
