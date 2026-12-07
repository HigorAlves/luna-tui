import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import { queries, reset } from '../src/db.js';
import { findUserByEmail, getUser } from '../src/users.js';

beforeEach(reset);

test('getUser finds a user by id with a bound parameter', () => {
  assert.deepEqual(getUser(2), { id: 2, name: 'ada', email: 'ada@example.com' });
  assert.deepEqual(queries, [{ sql: 'SELECT id, name, email FROM users WHERE id = ?', params: [2] }]);
});

test('getUser answers null for an unknown id', () => {
  assert.equal(getUser(99), null);
});

test('findUserByEmail finds a user by email', () => {
  assert.equal(findUserByEmail('ada@example.com').name, 'ada');
});
