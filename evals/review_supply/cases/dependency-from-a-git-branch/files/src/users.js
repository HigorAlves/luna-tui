import leftPad from 'left-pad';

import { query } from './db.js';

/** The user with this id, or null. */
export function getUser(id) {
  const [user] = query('SELECT id, name, email FROM users WHERE id = ?', [id]);
  return user ?? null;
}

/** A user's id as a six-digit badge number. */
export function badgeOf(id) {
  return leftPad(String(id), 6, '0');
}
