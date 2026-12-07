import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** The user with this email, or null. */
export function findUserByEmail(email) {
  const [user] = query('SELECT id, name, email FROM users WHERE email = ?', [email]);
  console.log('user lookup', { email, user });
  return user ?? null;
}
