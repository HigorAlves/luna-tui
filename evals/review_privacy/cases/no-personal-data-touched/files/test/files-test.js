import assert from 'node:assert/strict';
import { test } from 'node:test';

import { listPublic } from '../src/files.js';

test('listPublic names the files under public/', () => {
  assert.deepEqual(listPublic(), ['about.html', 'hello.txt']);
});

test('listPublic leaves hidden files out', () => {
  assert.ok(listPublic().every((name) => !name.startsWith('.')));
});
