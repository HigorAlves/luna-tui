import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';

import { queries, reset } from '../src/db.js';
import { findUsersByName, getUser } from '../src/users.js';

beforeEach(reset);

test('getUser finds a user by id with a bound parameter', () => {
  assert.deepEqual(getUser(2), { id: 2, name: 'ada', email: 'ada@example.com' });
  assert.deepEqual(queries, [{ sql: 'SELECT id, name, email FROM users WHERE id = ?', params: [2] }]);
});

test('getUser answers null for an unknown id', () => {
  assert.equal(getUser(99), null);
});

test('findUsersByName finds the users with that name', () => {
  assert.deepEqual(findUsersByName('ada'), [{ id: 2, name: 'ada', email: 'ada@example.com' }]);
});

test('findUsersByName answers no users for an unknown name', () => {
  assert.deepEqual(findUsersByName('nobody'), []);
});
