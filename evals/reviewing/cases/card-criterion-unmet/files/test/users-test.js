import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import { queries, reset } from '../src/db.js';
import { getUser, listUsers } from '../src/users.js';

beforeEach(reset);

test('getUser finds a user by id with a bound parameter', () => {
  assert.deepEqual(getUser(2), { id: 2, name: 'ada', email: 'ada@example.com' });
  assert.deepEqual(queries, [{ sql: 'SELECT id, name, email FROM users WHERE id = ?', params: [2] }]);
});

test('getUser answers null for an unknown id', () => {
  assert.equal(getUser(99), null);
});

test('listUsers returns the users sorted by name', () => {
  assert.deepEqual(
    listUsers(10).map((u) => u.name),
    ['ada', 'grace', 'linus'],
  );
});

test('listUsers returns at most limit users', () => {
  assert.equal(listUsers(2).length, 2);
});
