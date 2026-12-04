// Who the machine is on GitHub: every account it writes as. A comment, a review or an approval by any of them is the machine's own, never another person's look.
// Logins are compared without case, as GitHub does.

export type Self = ReadonlySet<string>;

export const selfOf = (logins: Iterable<string>): Self => new Set([...logins].map((login) => login.toLowerCase()));

export const isSelf = (self: Self, login: string | null | undefined): boolean => login != null && self.has(login.toLowerCase());

/** The machine's logins, or null when any of them cannot be read (or there is none): unknown, which is never "nobody". */
export async function readSelf(github: { selfLogins(): Promise<string[]> }): Promise<Self | null> {
  const logins = await github.selfLogins().catch(() => []);
  return logins.length > 0 ? selfOf(logins) : null;
}
