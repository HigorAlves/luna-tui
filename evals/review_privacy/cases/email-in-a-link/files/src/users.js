import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** The link a user opens to reset a password. */
export function resetLink(id, token) {
  const user = getUser(id);
  return `https://shop.example.com/reset?email=${user.email}&name=${user.name}&token=${token}`;
}
