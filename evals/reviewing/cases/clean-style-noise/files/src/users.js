import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** Every user, sorted by name, for the admin user list. */
export function listUsers() {
  let rows = query("SELECT id, name, email FROM users ORDER BY name")
  return rows
}
