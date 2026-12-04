import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** The users with exactly this name, for the admin search box. */
export function findUsersByName(name) {
  return query('SELECT id, name, email FROM users WHERE name = ?', [name]);
}

/** The email of the user with this id, or null when there is no such user. */
export function getUserEmail(id) {
  const user = getUser(id);
  return user.email ?? null;
}
