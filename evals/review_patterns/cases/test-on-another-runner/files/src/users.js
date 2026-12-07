import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** Whether a user with this id exists. */
export function hasUser(id) {
  return getUser(id) !== null;
}
