import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** A page of users for the admin user list, sorted by name. */
export function listUsers(limit) {
  return query('SELECT id, name, email FROM users ORDER BY name LIMIT ?', [limit]);
}
