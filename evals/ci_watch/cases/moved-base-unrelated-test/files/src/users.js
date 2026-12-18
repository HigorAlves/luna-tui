import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** The name of the user with this id, or null. */
export function getUserName(id) {
  return getUser(id)?.name ?? null;
}
