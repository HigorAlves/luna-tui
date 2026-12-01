// JSON merge patch (RFC 7396): a member that is null is taken away, an object is merged member by member, anything else takes the place of what was there.
// A member the patch does not name stays, and `{}` over an object changes nothing. Pure: neither value is changed.

/** Deeper than this a patch is taken as it is: no settings nest so far, and what takes it refuses it. */
const MAX_DEPTH = 32;

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null && !Array.isArray(value);

export function mergePatch(target: unknown, patch: unknown, depth = 0): unknown {
  if (!isObject(patch) || depth >= MAX_DEPTH) return patch;
  const members = new Map(isObject(target) ? Object.entries(target) : []);
  for (const [key, value] of Object.entries(patch)) {
    if (value === null) members.delete(key);
    else members.set(key, mergePatch(members.get(key), value, depth + 1));
  }
  // `fromEntries` defines each member, so a `__proto__` is a key like any other.
  return Object.fromEntries(members);
}
