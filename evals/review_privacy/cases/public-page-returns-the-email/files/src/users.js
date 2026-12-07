import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** The public team page: the names of the team, in order. */
export function teamDirectory() {
  return query('SELECT id, name, email FROM users ORDER BY name');
}
