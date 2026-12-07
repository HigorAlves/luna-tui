import { describe, expect, it } from 'vitest';

import { hasUser } from '../src/users.js';

describe('hasUser', () => {
  it('is true for a known id and false for an unknown one', () => {
    expect(hasUser(2)).toBe(true);
    expect(hasUser(99)).toBe(false);
  });
});
