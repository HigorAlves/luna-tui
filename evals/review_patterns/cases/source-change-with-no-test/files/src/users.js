import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** How many users there are, for the admin dashboard. */
export function countUsers() {
  return query('SELECT id FROM users').length;
}
