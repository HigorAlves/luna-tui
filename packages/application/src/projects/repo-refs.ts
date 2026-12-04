// A repository as a client names it: `host/owner/name`, `owner/name`, or (until B8) the absolute path of a checkout. What a name resolves to is still held to
// each route's own list of known repositories: resolving is not knowing.

/** `owner/name` of `owner/name` or `github.com/owner/name`; null for a path or anything else. */
export function parseSlug(given: string): string | null {
  const match = /^(?:github\.com\/)?([A-Za-z0-9][\w.-]*)\/([\w.-]+)$/i.exec(given.trim());
  if (!match || match[2] === "." || match[2] === "..") return null;
  return `${match[1]}/${match[2]}`;
}

export interface RepoRefs {
  /** The checkout a name stands for; null for an unknown name, and for a path, which stands for itself. */
  pathOf(given: string): Promise<string | null>;
  /** A checkout as the wire names it, `github.com/owner/name`; null for one with no GitHub remote. */
  nameOf(path: string): Promise<string | null>;
}

export function repoRefs({ resolve, originOf }: { resolve(slug: string): Promise<string | null>; originOf(path: string): Promise<string | null> }): RepoRefs {
  return {
    async pathOf(given) {
      const slug = parseSlug(given);
      return slug === null ? null : resolve(slug);
    },
    async nameOf(path) {
      const slug = await originOf(path).catch(() => null);
      return slug === null ? null : `github.com/${slug}`;
    },
  };
}
