// Ticket events reach the card. For a ticket that has a card (the watch reads each linked issue), a change of scope (title or description), of
// priority, of assignee, or a new comment is a row on the card, re-assesses the ticket, and is raised to the card's current stage: before Build the
// card's gate is marked for another look; during or after Build the card gets a flag and a person decides. A reassignment out of scope drafts a
// hand-over note and stops assessing. Nothing is posted: this file calls no write of the Tickets port, and its event rows carry no text from the ticket.
import type { CanonicalTicket, FactoryConfig } from "@hardness/contracts";

import { ticketId } from "@hardness/domain/shared";
import { inScope, scopeConfigured, settled } from "@hardness/domain/tickets";
import type { Pass } from "@application/ops/fence.ts";
import type { TicketIntake } from "./ticket-machine.ts";
import { type Draft, handoverDraft } from "./ticket-drafts.ts";
import type { TicketStore } from "./tickets.ts";

export type TicketChangeKind = "scope_edited" | "priority_changed" | "reassigned" | "new_comment";

const same = (a: string | null, b: string | null) => (a ?? "").trim().toLowerCase() === (b ?? "").trim().toLowerCase();

/** What changed between two reads. `postedTexts` are drafts a person posted: a comment that is one of them is not news. */
export function ticketChanges(prev: CanonicalTicket, next: CanonicalTicket, postedTexts: string[]): TicketChangeKind[] {
  const out: TicketChangeKind[] = [];
  if (prev.title !== next.title || prev.description !== next.description) out.push("scope_edited");
  if (!same(prev.priority, next.priority)) out.push("priority_changed");
  if (!same(prev.assignee, next.assignee)) out.push("reassigned");
  const posted = new Set(postedTexts.map((t) => t.trim()));
  // The tool keeps the newest comments only, so a new one is found by its time and author (by its text when the tool gives no time), never by the count.
  const idOf = (c: CanonicalTicket["comments"][number]) => `${c.at ?? ""}|${c.author}|${c.at ? "" : c.text}`;
  const seen = new Set(prev.comments.map(idOf));
  if (next.comments.some((c) => !seen.has(idOf(c)) && !posted.has(c.text.trim()))) out.push("new_comment");
  return out;
}

/** The card as the events need it. */
export interface EventCard {
  id: string;
  state: string;
  repoPath: string | null;
  worktreePath: string | null;
  branch: string | null;
}

const BEFORE_BUILD = new Set(["draft", "setup", "awaiting_setup", "triage", "awaiting_answers", "test_design", "awaiting_approval", "awaiting_test_check"]);

export interface TicketEventsDeps {
  store: TicketStore;
  machine: TicketIntake;
  pipeline: { record(id: string, kind: string, payload: Record<string, unknown>): Promise<void>; noteTicketChange(id: string, change: { fields: string[]; at: string }): Promise<void> };
  config(repoPath: string | null): Promise<FactoryConfig>;
  now?: () => Date;
}

/** The least time between two forced re-assessments of one ticket. */
export const REASSESS_GAP_MS = 10 * 60_000;

export class TicketEvents {
  private readonly now: () => Date;
  constructor(private readonly deps: TicketEventsDeps) {
    this.now = deps.now ?? (() => new Date());
  }

  /** Whether a ticket may be assessed again now: the edits have settled and the gap since the last forced one has passed. */
  private async mayReassess(key: string, next: CanonicalTicket, debounceSeconds: number): Promise<boolean> {
    const row = await this.deps.store.get(key);
    const last = typeof row?.clocks.lastReassessedAt === "string" ? Date.parse(row.clocks.lastReassessedAt) : NaN;
    const gap = Math.max(REASSESS_GAP_MS, debounceSeconds * 1000);
    return settled(next.updatedAt, this.now(), debounceSeconds) && (Number.isNaN(last) || this.now().getTime() - last >= gap);
  }

  private async mark(store: TicketStore, key: string, patch: Record<string, unknown>): Promise<void> {
    const row = await store.get(key);
    if (row) await store.setClocks(key, { ...row.clocks, ...patch });
  }

  /** The watch's read of a linked ticket. Returns what changed. Never posts; once the watch's pass has ended it keeps nothing more. */
  async handle(next: CanonicalTicket, card: EventCard, pass?: Pass): Promise<TicketChangeKind[]> {
    const store = pass ? pass.guard(this.deps.store) : this.deps.store;
    const pipeline = pass ? pass.guard(this.deps.pipeline) : this.deps.pipeline;
    const machine = pass ? pass.guard(this.deps.machine) : this.deps.machine;
    const ended = pass ? { pass } : {};
    const id = ticketId(next);
    const prev = await store.get(id);
    if (!prev) {
      await store.read(next);
      return [];
    }
    const posted = (prev.drafts as unknown as Draft[]).filter((d) => d.status === "posted").map((d) => d.text);
    const changes = ticketChanges(prev.canonical, next, posted);
    if (changes.length === 0) {
      // A re-assessment held back by the gap happens once it has passed, with the latest ticket.
      if (prev.clocks.reassessPending === true && (await this.mayReassess(id, next, (await this.deps.config(null)).tickets.debounce_seconds))) {
        await machine.ingest(next, { ...ended, repoPath: (prev.machineLinks.find((l) => l.kind === "repo")?.target ?? null), question: false, force: true } as never);
        await this.mark(store, id, { reassessPending: false, lastReassessedAt: this.now().toISOString() });
      }
      return [];
    }
    for (const kind of changes) await pipeline.record(card.id, `ticket.${kind}`, { key: next.key });
    // A new text reaches no store and no assessment before the safety screen has read it. A hold stops the re-assessment, and the card gets a flag with no text from the ticket.
    if (changes.some((k) => k === "scope_edited" || k === "new_comment")) {
      const screened = await machine.screenAndHold?.(next, { ...ended, repoPath: card.repoPath });
      if (screened?.held) {
        await pipeline.record(card.id, "ticket.held", { key: next.key, changes });
        return changes;
      }
    }

    const config = await this.deps.config(card.repoPath);
    const out = changes.includes("reassigned") && scopeConfigured(config.tickets) && !inScope(next, config.tickets);
    if (out) {
      await store.read(next);
      await store.updateDrafts(id, (current) => [...(current as unknown as Draft[]).filter((d) => d.kind !== "handover"), handoverDraft(next.key)] as unknown as Record<string, unknown>[]);
      await store.setMachine(id, { status: "handed_over" });
      await pipeline.record(card.id, "ticket.flag", { key: next.key, why: "reassigned_out_of_scope" });
      return changes;
    }
    if (await this.mayReassess(id, next, config.tickets.debounce_seconds)) {
      await machine.ingest(next, { ...ended, repoPath: card.repoPath, question: false, force: true } as never);
      await this.mark(store, id, { reassessPending: false, lastReassessedAt: this.now().toISOString() });
    } else {
      // Held back: the ticket is stored as it is now, and one re-assessment follows the gap.
      await store.read(next);
      await this.mark(store, id, { reassessPending: true });
    }
    const beforeBuild = BEFORE_BUILD.has(card.state);
    await pipeline.record(card.id, beforeBuild ? "ticket.gate_recheck" : "ticket.flag", { key: next.key, changes });
    const fields = [...(changes.includes("scope_edited") ? ["scope"] : []), ...(changes.includes("priority_changed") ? ["priority"] : [])];
    if (beforeBuild && fields.length > 0) await pipeline.noteTicketChange(card.id, { fields, at: new Date().toISOString() });
    if (changes.includes("new_comment") && card.state === "awaiting_answers") await pipeline.record(card.id, "ticket.answered", { key: next.key });
    return changes;
  }
}
