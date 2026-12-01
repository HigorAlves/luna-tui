// A card's ceiling in money (RFC 0014, The card's ceiling). Pure. The machine's `MACHINE_TASK_BUDGET_USD` is every card's ceiling until a card has its own
// (`POST /tasks/{id}/budget`), is lifted for an exempt card, and grows by one ceiling's worth for each approve at the budget gate.
import type { CardCeiling, TaskBudget } from "@hardness/contracts";

/** The most a card may have spent before the next stage asks: null when nothing limits it. */
export function limitOf(machineUsd: number | null, card: CardCeiling | undefined): { limitUsd: number | null; exempt: boolean } {
  if (card?.exempt === true) return { limitUsd: null, exempt: true };
  const base = card?.ceilingUsd ?? machineUsd;
  if (base === null) return { limitUsd: null, exempt: false };
  const granted = (card?.grants ?? []).reduce((sum, g) => sum + g.usd, 0);
  return { limitUsd: base + granted, exempt: false };
}

/** What one approve at the budget gate grants: one more ceiling's worth (the card's own, else the machine's), not one free stage and not unlimited; null where no ceiling applies. */
export function grantOf(machineUsd: number | null, card: CardCeiling | undefined, spentUsd: number, now: Date): NonNullable<CardCeiling["grants"]>[number] | null {
  if (card?.exempt === true) return null;
  const base = card?.ceilingUsd ?? machineUsd;
  return base === null ? null : { at: now.toISOString(), usd: base, spentUsd, by: "person" };
}

/** The ceiling in force as the board shows it. */
export function viewOf(machineUsd: number | null, card: CardCeiling | undefined): TaskBudget {
  const { limitUsd, exempt } = limitOf(machineUsd, card);
  return { ceilingUsd: limitUsd, exempt, grantedUsd: (card?.grants ?? []).reduce((sum, g) => sum + g.usd, 0) };
}

/** A request to `POST /tasks/{id}/budget` applied to what the card keeps: the grants stay as they were. A `ceilingUsd` of null takes the card's own ceiling away. */
export function applyCeilingInput(card: CardCeiling | undefined, input: { exempt: boolean } | { ceilingUsd: number | null }): CardCeiling {
  const { exempt: _exempt, ceilingUsd: _ceiling, ...rest } = card ?? {};
  if ("exempt" in input) return { ...rest, ...(card?.ceilingUsd !== undefined ? { ceilingUsd: card.ceilingUsd } : {}), ...(input.exempt ? { exempt: true } : {}) };
  return { ...rest, ...(card?.exempt ? { exempt: true } : {}), ...(input.ceilingUsd !== null ? { ceilingUsd: input.ceilingUsd } : {}) };
}
