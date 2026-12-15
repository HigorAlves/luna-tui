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

/** The repository a card moves to before its plan: the one repository triage names in `repos`, when its board spans several and that one is
 *  another with a checkout (GATHERAPP-6). Its own, several (the plan splits them), none, an unknown one or one with no checkout keep the card. */
export function homeFromTriage(input: { current: string | null; candidates: readonly RerouteCandidate[]; named: readonly string[] }): RerouteCandidate | null {
  const shortOf = (slug: string) => (slug.split("/").at(-1) ?? slug).toLowerCase();
  const hits = input.candidates.filter((c) => input.named.some((n) => n.toLowerCase() === c.slug.toLowerCase() || shortOf(n) === shortOf(c.slug)));
  if (hits.length !== 1 || input.named.length !== 1) return null;
  const to = hits[0]!;
  return to.path !== null && to.path !== input.current ? to : null;
}

const REPO_WORD = /\brepo(?:s|sitory|sitories)?\b/i;
const DIRECTION_WORD = /\b(?:back-?end|front-?end|other|another|different)\b/i;

/** The candidates the words name, by short name or by `owner/name`, case-insensitive, on word boundaries. */
function namedIn(text: string, candidates: readonly RerouteCandidate[]): RerouteCandidate[] {
  const words = text.toLowerCase();
  return candidates.filter((c) => [c.slug, c.slug.split("/").at(-1)!].some((name) => new RegExp(`\\b${escape(name.toLowerCase())}\\b`).test(words)));
}

/** Whether a planning question asks which repository the card belongs in, on a card whose board spans several: it names another of them, or
 *  speaks of a repository with a direction ("the backend repository", "another repo"). Conservative: a question about the code stays a question. */
export function asksWhichRepository(input: { current: string | null; candidates: readonly RerouteCandidate[]; text: string }): boolean {
  if (input.candidates.length < 2) return false;
  if (namedIn(input.text, input.candidates.filter((c) => c.path !== input.current)).length > 0) return true;
  return REPO_WORD.test(input.text) && DIRECTION_WORD.test(input.text);
}

/** The repository a person's answer to a planning question sends the card to: the one other repository with a checkout that it names; or,
 *  when the question asked which repository and only one other exists, an answer that points away from this one (GATHERAPP-6:
 *  "re-run against the backend repository"). Null keeps the card where it is. */
export function answerNamesRepository(input: { current: string | null; candidates: readonly RerouteCandidate[]; text: string; asked: string }): RerouteCandidate | null {
  const others = input.candidates.filter((c) => c.path !== null && c.path !== input.current);
  const named = namedIn(input.text, others);
  if (named.length === 1) return named[0]!;
  if (named.length > 1 || others.length !== 1) return null;
  const here = input.candidates.filter((c) => c.path === input.current);
  if (namedIn(input.text, here).length > 0) return null;
  const pointsAway = REPO_WORD.test(input.text) && DIRECTION_WORD.test(input.text);
  return pointsAway && asksWhichRepository({ current: input.current, candidates: input.candidates, text: input.asked }) ? others[0]! : null;
}

const escape = (text: string): string => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
