// How far a card's source is trusted. A GitHub issue or PR from someone outside the repository's own people is text from a stranger:
// the card still runs, but in its own cache volume and, when the owner's policy says so, under another container runtime.
import type { TaskSource } from "@hardness/contracts";

export type Trust = "trusted" | "untrusted";

/** GitHub's `author_association` values that name the repository's own people. */
export const TRUSTED_ASSOCIATIONS: ReadonlySet<string> = new Set(["OWNER", "MEMBER", "COLLABORATOR"]);

/**
 * True for a review bot that `settings/github` `trustedBots` names. GitHub gives a bot no association, so its review comments are a stranger's
 * unless a person names it. Only a `[bot]` login matches: a person cannot have one, so a person's account with the bot's name stays a stranger.
 */
export function isTrustedBot(login: string, trustedBots: readonly string[]): boolean {
  const name = login.toLowerCase();
  return name.endsWith("[bot]") && trustedBots.some((bot) => bot.toLowerCase() === name);
}

/** The task note for an untrusted card: what sets it apart (its own cache; the runtime when the policy names one). */
export function untrustedNote(size: { cacheTrust?: Trust; runtime?: string; released?: boolean; untrustedOrigin?: boolean }): string {
  const parts = [size.cacheTrust === "untrusted" ? "its own cache volume" : "the shared cache volume (cache.split_by_trust is off)", `the ${size.runtime ?? "runc"} container runtime`];
  const why = size.released ? "a person released this ticket after the safety screen held it" : size.untrustedOrigin ? "it was made from a card that runs untrusted" : "its GitHub author is not an owner, member or collaborator";
  return `This card runs untrusted (${why}): ${parts.join(" and ")}.`;
}

/** True for a card whose ticket the safety screen held and a person released. Whatever its source, the card runs untrusted. */
export const safetyReleasedOf = (source: TaskSource | null | undefined): boolean => (source as { safetyReleased?: boolean } | null | undefined)?.safetyReleased === true;

/** True for a card that a split made from a card that runs untrusted. Whatever its source, the card runs untrusted. */
export const untrustedOriginOf = (source: TaskSource | null | undefined): boolean => (source as { untrustedOrigin?: boolean } | null | undefined)?.untrustedOrigin === true;

/**
 * `untrusted` for a card whose ticket a person released from the safety hold, whatever its source.
 * `untrusted` for a child of a card that runs untrusted (`untrustedOrigin`), whatever its source.
 * `untrusted` for a card whose source is a GitHub issue or PR with no recorded association, or one outside `OWNER|MEMBER|COLLABORATOR`.
 * `trusted` for every other source. Pure.
 */
export function trustOf(task: { source?: TaskSource | null }): Trust {
  const source = task.source;
  if (safetyReleasedOf(source) || untrustedOriginOf(source)) return "untrusted";
  if (!source || (source.kind !== "github" && source.kind !== "github_pr")) return "trusted";
  return TRUSTED_ASSOCIATIONS.has(source.authorAssociation ?? "") ? "trusted" : "untrusted";
}
