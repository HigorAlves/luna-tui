import { test } from 'node:test';
import assert from 'node:assert/strict';
import { appRows, packageRow, percent, render, under, underFloors } from './coverage.mjs';

const file = (path, coveredLines, executableLines) => ({ path, coveredLines, executableLines });

test('the app rows sum the files under a Logic or an API folder of apple/Luna', () => {
  const rows = appRows({ targets: [{ files: [
    file('/x/apple/Luna/Features/Board/Logic/A.swift', 9, 10),
    file('/x/apple/Luna/Features/Board/Logic/Sub/B.swift', 1, 10),
    file('/x/apple/Luna/Features/Board/API/C.swift', 3, 4),
    file('/x/apple/Luna/Features/Board/Live/D.swift', 5, 5),
    file('/x/apple/LunaTests/Features/Logic/E.swift', 5, 5),
  ] }] });
  assert.deepEqual(rows.Logic, { covered: 10, executable: 20 });
  assert.deepEqual(rows.API, { covered: 3, executable: 4 });
});

test('a file listed by two targets counts once', () => {
  const f = file('/x/apple/Luna/Features/A/Logic/A.swift', 1, 2);
  assert.deepEqual(appRows({ targets: [{ files: [f] }, { files: [f] }] }).Logic, { covered: 1, executable: 2 });
});

test('a package row counts its Sources only', () => {
  const lines = (covered, count) => ({ summary: { lines: { covered, count } } });
  const row = packageRow({ data: [{ files: [
    { filename: '/p/Core/Sources/Core/A.swift', ...lines(8, 10) },
    { filename: '/p/Core/Tests/CoreTests/A.swift', ...lines(5, 5) },
  ] }] }, '/p/Core');
  assert.deepEqual(row, { covered: 8, executable: 10 });
});

test('the floor names the rows under it', () => {
  const rows = { a: { covered: 9, executable: 10 }, b: { covered: 1, executable: 2 } };
  assert.equal(percent(rows.a), 90);
  assert.deepEqual(under(rows, 90), ['b']);
  assert.deepEqual(under(rows, 50), []);
  assert.match(render(rows), /^a +90\.0%/);
});

test('each row has its own floor, and 90 when the file names none', () => {
  const rows = { 'App Logic': { covered: 89, executable: 100 }, 'Package Small': { covered: 20, executable: 100 }, 'Package Low': { covered: 17, executable: 100 } };
  assert.deepEqual(underFloors(rows, { 'Package Small': 18, 'Package Low': 18 }), ['App Logic (89.0% < 90%)', 'Package Low (17.0% < 18%)']);
  assert.deepEqual(underFloors(rows, { 'App Logic': 89, 'Package Small': 18, 'Package Low': 17 }), []);
});

test('a row with no lines has nothing to measure: no floor fails it, and the report says so', () => {
  const rows = { 'App API': { covered: 0, executable: 0 }, b: { covered: 1, executable: 2 } };
  assert.deepEqual(underFloors(rows, { 'App API': 84, b: 50 }), []);
  assert.deepEqual(under(rows, 90), ['b']);
  assert.match(render(rows), /^App API +no lines$/m);
});
