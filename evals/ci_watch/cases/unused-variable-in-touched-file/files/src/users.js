import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const limit = 1;
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}
