import { query } from './db.js';

/** The user with this id, or null when the id is unknown. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}
