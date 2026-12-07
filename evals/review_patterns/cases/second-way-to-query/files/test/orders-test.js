import assert from 'node:assert/strict';
import { test } from 'node:test';

import { ordersOf } from '../src/orders.js';

test('ordersOf answers the orders of one user', () => {
  assert.deepEqual(ordersOf(2).map((o) => o.id), [1, 2]);
});
