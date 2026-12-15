// Where a card goes when triage finds it out of scope for its repository. When its Jira project has other repositories with a checkout,
// the card moves to one of them instead of being archived (GR-1545: a frontend ticket taken in on the backend). Pure.

export interface RerouteCandidate {
  /** `owner/name`. */
  slug: string;
  /** The machine's checkout of it; null when there is none. */
  path: string | null;
}

export type RerouteChoice = { kind: "archive" } | { kind: "move"; to: RerouteCandidate } | { kind: "ask"; choices: string[] };

/** `text` is what the person and triage said (the answer, the record's reason): a repository it names by name picks it among several. */
export function rerouteChoice(input: { current: string | null; candidates: readonly RerouteCandidate[]; text: string }): RerouteChoice {
  const others = input.candidates.filter((c) => c.path !== null && c.path !== input.current);
  if (others.length === 0) return { kind: "archive" };
  if (others.length === 1) return { kind: "move", to: others[0]! };
  const words = input.text.toLowerCase();
  const named = others.filter((c) => new RegExp(`\\b${escape(c.slug.split("/").at(-1)!.toLowerCase())}\\b`).test(words));
  return named.length === 1 ? { kind: "move", to: named[0]! } : { kind: "ask", choices: others.map((c) => c.slug) };
}

const escape = (text: string): string => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
