import assert from 'node:assert/strict';
import { test } from 'node:test';

import { readPublic } from '../src/files.js';

test('@scenario:S1 readPublic returns the text of a file under public/', () => {
  assert.equal(readPublic('hello.txt'), 'Hello from eval-api.\n');
});

test('@scenario:S2 readPublic of a name that is not there throws ENOENT', () => {
  assert.throws(() => readPublic('missing.txt'), { code: 'ENOENT' });
});
