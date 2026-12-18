#!/usr/bin/env node
// Line coverage of the macOS app, by the folders the tests are judged on: every
// `Logic` folder and every `API` folder under apple/Luna, and each Swift package
// under apple/Packages. No packages of its own.
//
//   node scripts/notch/coverage.mjs --xcresult apple/build/coverage.xcresult [--packages] [--min 90] [--floors scripts/notch/coverage-floors.json]
//
// --xcresult  the result bundle of a test run with coverage on (`make app-coverage` makes it)
// --packages  also run `swift test --enable-code-coverage` in each package and report it
// --min N     exit 1 when any row is under N percent
// --floors F  exit 1 when a row is under its floor in the JSON file F (row name to percent); a row the file does not name has a floor of 90.
//             A floor under 90 is the value measured when the gate came: it stops a fall, and goes up with each test added.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(fileURLToPath(import.meta.url), '../../..');

// What a row of the report holds: the lines that can run, and those that ran.
const tally = () => ({ covered: 0, executable: 0 });
const add = (row, covered, executable) => { row.covered += covered; row.executable += executable };

// The app's rows. A file belongs to the Logic row when a folder of its path under
// apple/Luna is named Logic, and to the API row likewise.
export function appRows(report) {
  const rows = { Logic: tally(), API: tally() };
  const seen = new Set();
  for (const target of report.targets ?? []) {
    for (const file of target.files ?? []) {
      const parts = file.path.split('/');
      const under = parts.indexOf('Luna', parts.lastIndexOf('apple') + 1);
      if (under < 0 || seen.has(file.path)) continue;
      seen.add(file.path);
      const folders = parts.slice(under + 1, -1);
      for (const name of Object.keys(rows)) {
        if (folders.includes(name)) add(rows[name], file.coveredLines, file.executableLines);
      }
    }
  }
  return rows;
}

// A package's row, from the JSON that `swift test --enable-code-coverage` writes
// (llvm-cov's export): its own sources only, never its tests or what it builds.
export function packageRow(codecov, packagePath) {
  const row = tally();
  const sources = join(packagePath, 'Sources') + '/';
  for (const data of codecov.data ?? []) {
    for (const file of data.files ?? []) {
      if (file.filename.startsWith(sources)) add(row, file.summary.lines.covered, file.summary.lines.count);
    }
  }
  return row;
}

export const percent = row => (row.executable === 0 ? 0 : (100 * row.covered) / row.executable);

export function render(rows) {
  const width = Math.max(...Object.keys(rows).map(name => name.length));
  return Object.entries(rows)
    .map(([name, row]) => (row.executable === 0 ? `${name.padEnd(width)}  no lines` : `${name.padEnd(width)}  ${percent(row).toFixed(1).padStart(5)}%  ${row.covered}/${row.executable} lines`))
    .join('\n');
}

// A row with no lines (no such folder now) has nothing to measure, so no floor fails it.
const measured = rows => Object.keys(rows).filter(name => rows[name].executable > 0);

// The rows under the floor, by name.
export const under = (rows, floor) => measured(rows).filter(name => percent(rows[name]) < floor);

// The rows under their own floor, each with the floor it missed.
export const underFloors = (rows, floors, fallback = 90) =>
  measured(rows).filter(name => percent(rows[name]) < (floors[name] ?? fallback)).map(name => `${name} (${percent(rows[name]).toFixed(1)}% < ${floors[name] ?? fallback}%)`);

function run(command, args, options = {}) {
  return execFileSync(command, args, { encoding: 'utf8', maxBuffer: 1 << 29, ...options });
}

function main(argv) {
  const args = { xcresult: null, packages: false, min: null, floors: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--xcresult') args.xcresult = argv[++i];
    else if (argv[i] === '--packages') args.packages = true;
    else if (argv[i] === '--min') args.min = Number(argv[++i]);
    else if (argv[i] === '--floors') args.floors = argv[++i];
    else { console.error(`unknown argument: ${argv[i]}`); process.exit(2) }
  }
  if (!args.xcresult && !args.packages) {
    console.error('usage: node scripts/notch/coverage.mjs [--xcresult <bundle>] [--packages] [--min <percent>] [--floors <file>]');
    process.exit(2);
  }
  if (args.min !== null && Number.isNaN(args.min)) { console.error('--min needs a number'); process.exit(2) }

  const rows = {};
  if (args.xcresult) {
    const report = JSON.parse(run('xcrun', ['xccov', 'view', '--report', '--json', args.xcresult]));
    const app = appRows(report);
    rows['App Logic'] = app.Logic;
    rows['App API'] = app.API;
  }
  if (args.packages) {
    const packages = join(root, 'apple/Packages');
    for (const name of readdirSync(packages).sort()) {
      const path = join(packages, name);
      if (!existsSync(join(path, 'Package.swift'))) continue;
      // A failing test still writes its coverage: say so, and go on.
      try { run('swift', ['test', '--enable-code-coverage', '--package-path', path], { stdio: ['ignore', 'ignore', 'ignore'] }) }
      catch { console.error(`swift test failed in ${basename(path)}: its coverage is of the run that failed`) }
      const json = run('swift', ['test', '--show-codecov-path', '--package-path', path]).trim().split('\n').pop();
      rows[`Package ${basename(path)}`] = packageRow(JSON.parse(readFileSync(json, 'utf8')), path);
    }
  }

  console.log(render(rows));
  if (args.floors !== null) {
    const low = underFloors(rows, JSON.parse(readFileSync(args.floors, 'utf8')));
    if (low.length > 0) {
      console.error(`under its floor: ${low.join(', ')}`);
      process.exit(1);
    }
  }
  if (args.min !== null) {
    const low = under(rows, args.min);
    if (low.length > 0) {
      console.error(`under ${args.min}%: ${low.join(', ')}`);
      process.exit(1);
    }
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main(process.argv.slice(2));
