import { table } from 'report-kit';

import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** Every user as a text table, for the weekly report. */
export function userReport() {
  return table(query('SELECT id, name FROM users ORDER BY name'));
}
