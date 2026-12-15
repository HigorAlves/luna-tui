// The Ticket Machine: a ticket in scope is read, checked for validity, assessed, recommended, and its replies drafted, and then it WAITS. The
// rule of this wave: nothing leaves the machine without a person's tap. `ingest` never calls a writing method of the `Tickets` port and never makes
// a card; only `approve`, `edit` and `card`, each started by a person's request, do. A clock or an event handler has no path to them.
import { splitOutline } from "@hardness/domain/pipeline";
import { createHash } from "node:crypto";

import { type BacklogAddInput, SplitChild, type CanonicalTicket, type FactoryConfig, PACKS, type SizeContext, type SplitContext, type TaskSource, type TicketContext, TicketSafety, applyPolicy, sizeLimits, sizeVerdict } from "@hardness/contracts";

import { z } from "zod";

import { IdempotencyConflictError } from "@hardness/domain/tasks";
import { issueId, parseIssueId, siteName, siteOfTicket, ticketId } from "@hardness/domain/shared";
import { carriesSecret, postable, trustOf } from "@hardness/domain/shared";
import { decompositionLoop } from "@application/planning/stages/decompose.ts";
import type { Candidate } from "@hardness/domain/shared";
import { buildValidityContext } from "./ticket-validity.ts";
import type { AssessAnswer } from "@hardness/domain/tickets";
import { type AssessDeps, type AssessmentRecord, assessTicket } from "./ticket-assess.ts";
import { type Draft, type RecommendDeps, type ReplyDeps, assessmentDraft, declineDraft, parkDraft, reminderDraft, editDraft, ignoreDraft, splitDraft, draftHash, needsInfoDraft, notOursDraft, recommendWithDecision } from "./ticket-drafts.ts";
import { cardText, contentHash, ticketClocks } from "@hardness/domain/tickets";
import { enrichTicket } from "./ticket-enrich.ts";
import { HeldSafetyError, NotHeldError, NotScreenedError, SafetyChangedError, TicketRefusal } from "./ticket-refusals.ts";
import { type TicketScreen, rawOf } from "./ticket-screen.ts";
import { type SizeDecision, type SizedCard, similarCards, sizeContextOf, sizeDecisionOf } from "@application/planning/size-estimate.ts";
import { type ValidityDeps, checkValidity } from "./ticket-validity.ts";
import { Fence, type Pass } from "@application/ops/fence.ts";
import { joinedPass } from "@application/jira/joined-pass.ts";
import { SiteRequiredError } from "@application/jira/jira.ts";
import type { NewTask } from "@application/pipeline/pipeline.ts";
import type { TicketRow, TicketStore, Tickets } from "./tickets.ts";

/** What the intakes hand a ticket to. */
export interface TicketIntake {
  /**
   * `pass` is the caller's: once it has ended, nothing more is kept. `released` is set for a ticket that a person read and released. The screen skips it.
   * `screened` is the hash that `screenAndHold` answered. The machine skips the screen only when the text of `ticket` has that hash.
   */
  ingest(ticket: CanonicalTicket, ctx: { repoPath: string | null; question: boolean; force?: boolean; released?: boolean; screened?: { hash: string }; pass?: Pass }): Promise<unknown>;
  /**
   * The safety screen alone, for an intake that reads the text of a ticket before it ingests the ticket. The classifier is one such reader.
   * The machine holds a ticket that is not safe, with the status `held_safety`, and `held` is true. `failed` means that the screen could not answer, so the intake tries again on its next poll.
   * `hash` is the hash of the text that the screen read. The intake hands it to `ingest` as `screened`. It is absent when no screen is wired.
   * When it is absent, or no screen is wired, nothing is screened here.
   */
  screenAndHold?(ticket: CanonicalTicket, ctx: { repoPath: string | null; pass?: Pass }): Promise<{ held: boolean; failed?: boolean; hash?: string }>;
}

export class TicketNotFound extends Error {
  constructor(key: string) {
    super(`no ticket ${key.slice(0, 80)}`);
    this.name = "TicketNotFound";
  }
}

export { HeldSafetyError, NotHeldError, NotScreenedError, SafetyChangedError, TicketRefusal };

const JIRA_KEY = /^[A-Z][A-Z0-9_]{0,40}-\d{1,9}$/;
const GITHUB_KEY = /^([\w.-]{1,100})\/([\w.-]{1,100})#(\d{1,9})$/;

/** A key from a request (a Jira key, `<site>/<key>`, or `owner/repo#n`), checked before it reaches a store or an adapter. */
export function parseTicketKey(raw: string): string {
  if (raw.length > 600 || !(JIRA_KEY.test(raw) || GITHUB_KEY.test(raw) || parseIssueId(raw))) throw new TicketNotFound(raw);
  return raw;
}

const hashOf = (text: string): string => createHash("sha256").update(text).digest("hex").slice(0, 16);

export type DraftView = Draft & { hash: string };
export interface TicketView {
  /** What names the ticket on every route: its site and key for a Jira ticket. */
  id: string;
  key: string;
  /** The Jira site; null for a GitHub ticket. */
  site: string | null;
  canonical: CanonicalTicket;
  status: string | null;
  assessments: Record<string, unknown>[];
  drafts: DraftView[];
  cardId: string | null;
  clocks: Record<string, unknown>;
  /** Where approving a split draft creates the child tickets: the Jira project or the GitHub repository of this ticket's own key; null when the key is neither. */
  splitTarget: string | null;
  /** The repository the ticket was taken in for (the luna.yaml whose intake found it); null until it is linked. */
  repo: string | null;
  /** Why the safety screen holds this ticket. It is null unless the status is `held_safety`. */
  safety: TicketSafety | null;
}

export interface TicketMachineDeps {
  store: TicketStore;
  /** The tracker port for a tool, on the ticket's own site for Jira (null: one that says none): used only by a tap. */
  port(tool: CanonicalTicket["tool"], site: string | null): Tickets;
  /** The cards and backlog items this ticket's audience may see: filtered by `canSeeKept` against its reporter, failing closed. */
  candidates(ticket: CanonicalTicket, repoPath: string | null): Promise<Candidate[]>;
  config(repoPath: string | null): Promise<FactoryConfig>;
  locate?(repoPath: string | null, text: string): Promise<string[]>;
  /** Makes a card through `create_card`, once per `key`: a second call with the key answers the card the first made (`cardOnce`). */
  createCard(input: NewTask, key: string): Promise<{ id: string }>;
  validity: ValidityDeps;
  /** The safety screen. It reads the ticket before anything else does. When it is absent, the machine screens no ticket. */
  screen?: TicketScreen;
  assess: Pick<AssessDeps, "decide">;
  /**
   * The size estimate (wave 15): the typed decision `size_estimate` on the ticket's text, and the counted diff of closed cards by id. Only the closed cards among
   * `candidates` (already filtered to what the ticket's audience may see) are looked up. Absent, an assessment carries no estimate.
   */
  size?: { decide(context: SizeContext, repoPath: string | null): Promise<Record<string, unknown>>; counted?(ids: string[]): Promise<Array<{ id: string; added: number; removed: number }>> };
  /** The decomposer (an agent pack) and `split_check`, for a ticket whose recommendation is `split`. Absent, a ticket over the limit is only recommended `split`. */
  split?: { decompose(context: SplitContext, repoPath: string | null): Promise<Record<string, unknown>>; check: ((context: SplitContext, repoPath: string | null) => Promise<Record<string, unknown>>) | null };
  recommend: RecommendDeps;
  reply: ReplyDeps;
  /** The shared backlog, for `schedule` and for keeping an item's rank in step with a re-assessment. */
  /** Ground truth: what a tap says about the decision `ticket_recommend` made (the decision log's `learned`), and what was done to a draft (a file beside a gate's). Absent: nothing is kept. */
  truth?: {
    learned(fact: { pack: "ticket_recommend" | "ticket_validity" | "ticket_safety"; recordId: string; label: Record<string, Record<string, unknown>>; source: string; kind: "person" | "fact" | "outcome"; repoPath?: string | null }): Promise<boolean>;
    draft(entry: { key: string; draft: string; kind: string; did: "sent" | "edited" | "ignored"; original: string; final: string | null; at: string; repoPath?: string | null }): Promise<void>;
  };
  /** The label the GitHub intake watches for: a child ticket made on GitHub carries it, so the intake sees it. */
  intakeLabel?: string;
  backlog?: { upsertFromSource(input: BacklogAddInput, options: { createIfMissing: boolean }): Promise<{ id: string; created: boolean } | null> };
  /** GitHub's `author_association` of one issue, through the GitHub port: asked only for a GitHub ticket that carries none. A rejection leaves it absent (the card runs untrusted). */
  association?(slug: string, number: number): Promise<string | null>;
  /** Logs a fact on a card (`pipeline.record`): the note that a card's trust could not be read. */
  record?(cardId: string, kind: string, payload: Record<string, unknown>): Promise<void>;
  now?: () => Date;
}

/** Fixed words and two numbers: why a ticket is split before it is planned; null when the estimate rules nothing. */
function splitReason(decision: SizeDecision, limits: ReturnType<typeof sizeLimits>): string | null {
  if (decision.sure && sizeVerdict(decision.estLoc, limits) === "over") return `estimated at about ${decision.estLoc} lines, over the limit of ${limits.hard}`;
  // "Not reviewable" alone never splits a ticket that is within the repo's target: the plan's gate carries it as a flag.
  if (decision.reviewableNo && decision.estLoc > limits.target[1]) return "a reviewer could not read it as one change";
  return null;
}

/** The card for `key`, made once: a retry after a crash (or a retaken claim) answers the card already made, even when the order's body changed since (a reassessment moved a hint). */
export async function cardOnce(pipeline: { createTaskOnce(order: NewTask & Record<string, unknown>, key: string): Promise<{ task: { id: string } }> }, input: NewTask, key: string): Promise<{ id: string }> {
  try {
    return { id: (await pipeline.createTaskOnce(input as NewTask & Record<string, unknown>, key)).task.id };
  } catch (error) {
    if (error instanceof IdempotencyConflictError) return { id: error.taskId };
    throw error;
  }
}

/** How long a claim on a ticket's card creation holds before a retry may take it (a machine that died between the card and the link; the card's own key then returns the card already made). */
const CARD_CLAIM_MS = 10 * 60_000;

/** The source a ticket's card or candidate lookup carries; a GitHub one holds the author association the ticket was read with. */
export const ticketSource = (t: CanonicalTicket): TaskSource => {
  const gh = GITHUB_KEY.exec(t.key);
  if (t.tool === "github" && gh) return { kind: "github", repo: `${gh[1]}/${gh[2]}`, number: Number(gh[3]), url: t.permalink, ...(t.authorAssociation ? { authorAssociation: t.authorAssociation } : {}) };
  const site = siteOfTicket(t);
  return { kind: "jira", key: t.key, url: t.permalink, issueType: t.type, ...(site ? { site } : {}) };
};
const sourceOf = ticketSource;

/**
 * The source that a card or backlog item of this row carries. It is the source of the ticket.
 * It is marked `safetyReleased` when a person released the ticket from the safety hold.
 * It is marked `untrustedOrigin` when the ticket is a split child of a ticket that runs untrusted.
 */
const sourceOfRow = (row: Pick<TicketRow, "machineLinks">, t: CanonicalTicket): TaskSource => {
  const source = ticketSource(t);
  if (source.kind !== "github" && source.kind !== "jira") return source;
  return { ...source, ...(row.machineLinks.some((l) => l.kind === "safety_released") ? { safetyReleased: true } : {}), ...(row.machineLinks.some((l) => l.kind === "untrusted_origin") ? { untrustedOrigin: true } : {}) };
};

/** The machine screens a ticket held as `screen_failed` again at most this often. A model outage then costs one call per ticket per window, not one call per poll. */
const SCREEN_RETRY_MS = 10 * 60_000;

/** What a split child takes from its origin: the hash of a release, and whether the origin runs untrusted. */
interface Inherit {
  released: string | null;
  untrusted: boolean;
}

/** The id of another ticket a ticket's links name: a split's parts and siblings are on its own site, so a link holds their key alone. */
const beside = (row: Pick<TicketRow, "site">, key: string): string => (row.site && JIRA_KEY.test(key) ? issueId(row.site, key) : key);

/** The id of the ticket a card's source names; null when it is neither a Jira issue nor a GitHub one. */
export function ticketIdOfSource(source: unknown): string | null {
  const x = (source ?? {}) as Record<string, unknown>;
  if (x.kind === "github" && typeof x.repo === "string") return `${x.repo}#${String(x.number)}`;
  if (x.kind !== "jira" || typeof x.key !== "string") return null;
  const site = siteName(typeof x.site === "string" ? x.site : null) ?? siteName(typeof x.url === "string" ? x.url : null);
  return site ? issueId(site, x.key) : x.key;
}
const namesTicket = (id: string): boolean => JIRA_KEY.test(id) || GITHUB_KEY.test(id) || parseIssueId(id) !== null;

/** The repository a ticket is linked to, when one is. */
const repoOf = (row: Pick<TicketRow, "machineLinks">): string | null => row.machineLinks.find((l) => l.kind === "repo")?.target ?? null;

export class TicketMachine implements TicketIntake {
  private readonly now: () => Date;
  private readonly fence = new Fence();
  private readonly running = new Set<Promise<unknown>>();
  constructor(private readonly deps: TicketMachineDeps) {
    this.now = deps.now ?? (() => new Date());
  }

  /** The ticket with its author association: as read, else asked once of GitHub. A failed read leaves it absent, so the card stays untrusted. */
  private async withAssociation(t: CanonicalTicket): Promise<{ ticket: CanonicalTicket; unread: boolean }> {
    const gh = GITHUB_KEY.exec(t.key);
    if (t.tool !== "github" || !gh || t.authorAssociation || !this.deps.association) return { ticket: t, unread: t.tool === "github" && !t.authorAssociation };
    try {
      const found = await this.deps.association(`${gh[1]}/${gh[2]}`, Number(gh[3]));
      return found ? { ticket: { ...t, authorAssociation: found.slice(0, 40) }, unread: false } : { ticket: t, unread: true };
    } catch {
      return { ticket: t, unread: true };
    }
  }

  /** Ends every ingest and sweep under way: what each was about to keep is not kept. A person's tap is not ended: what it sent has to be kept. */
  stop(): void {
    this.fence.renew();
  }

  start(): void {
    this.fence.renew();
  }

  /** Resolves once no ingest or sweep is under way. */
  async settled(): Promise<void> {
    while (this.running.size > 0) await Promise.allSettled([...this.running]);
  }

  private tracked<T>(work: Promise<T>): Promise<T> {
    this.running.add(work);
    const gone = () => void this.running.delete(work);
    work.then(gone, gone);
    return work;
  }

  /** Screens a ticket and holds it when it is not safe. Its row gets `held_safety`, the drafts that are not posted go, and nothing is written to the tracker. */
  private async screenHold(ticket: CanonicalTicket, repoPath: string | null, at: Date, pass: Pass): Promise<{ held: boolean; hash: string; failed: boolean }> {
    const { store } = this.deps;
    const id = ticketId(ticket);
    const screened = await this.deps.screen!.screen(ticket, repoPath);
    pass.check();
    if (screened.verdict === "safe") {
      // A changed text that reads safe lets a held or archived ticket go, as `ingest` moves its status on. A release mark stays: its card still runs untrusted.
      if (holding((await store.get(id))?.machineStatus)) await store.setMachine(id, { status: null });
      return { held: false, hash: screened.hash, failed: false };
    }
    await store.read(ticket);
    await store.appendAssessment(id, { at: at.toISOString(), outcome: "held_safety", verdict: screened.verdict, reasons: screened.reasons, hash: screened.hash, ...(screened.recordId ? { recordId: screened.recordId } : {}) });
    await store.updateDrafts(id, (current) => (current as unknown as Draft[]).filter((d) => d.status === "posting" || d.status === "posted") as unknown as Record<string, unknown>[]);
    const kept = ((await store.get(id))?.machineLinks ?? []).filter((l) => l.kind !== "repo");
    await store.setMachine(id, { status: "held_safety", ...(repoPath ? { links: [...kept, { kind: "repo", target: repoPath }] } : {}) });
    return { held: true, hash: screened.hash, failed: (screened.reasons as string[]).includes("screen_failed") };
  }

  /**
   * The safety screen on its own, before validity. It is for an intake that must keep the text of a ticket from its classifier.
   * The machine does not screen a ticket again when its text is the one that the screen read last, unless the screen failed on it. The row says what became of the ticket.
   * Without a screen, the machine holds nothing.
   */
  async screenAndHold(ticket: CanonicalTicket, ctx: { repoPath: string | null; pass?: Pass }): Promise<{ held: boolean; failed?: boolean; hash?: string }> {
    if (!this.deps.screen) return { held: false };
    const pass = joinedPass([this.fence.pass(), ...(ctx.pass ? [ctx.pass] : [])]);
    return this.tracked(
      (async () => {
        const prev = await this.deps.store.get(ticketId(ticket));
        pass.check();
        if (prev?.machineStatus && screenHashOf(prev) === contentHash(rawOf(ticket)) && !screenRetryDue(prev, this.now())) {
          // A hold for a failure is tried again after its window. Inside the window, the intake learns that the screen failed and asks again on a later poll.
          // An archived ticket stays out until its text changes.
          return { held: holding(prev.machineStatus), ...(screenFailedOn(prev) ? { failed: true } : {}), hash: contentHash(rawOf(ticket)) };
        }
        const out = await this.screenHold(ticket, ctx.repoPath, this.now(), pass);
        return { held: out.held, ...(out.failed ? { failed: true } : {}), hash: out.hash };
      })(),
    );
  }

  /** Reads a ticket and holds its drafts. Writes nothing to the tracker and makes no card. Throws a `FencedError` once its pass has ended. */
  ingest(ticket: CanonicalTicket, ctx: { repoPath: string | null; question: boolean; force?: boolean; released?: boolean; screened?: { hash: string }; pass?: Pass }): Promise<void> {
    return this.tracked(this.take(ticket, ctx, joinedPass([this.fence.pass(), ...(ctx.pass ? [ctx.pass] : [])])));
  }

  /** Each group of writes is begun only under a pass that has not ended, and then made whole: an assessment never stands without its drafts and status. */
  private async take(ticket: CanonicalTicket, ctx: { repoPath: string | null; question: boolean; force?: boolean; released?: boolean; screened?: { hash: string } }, pass: Pass): Promise<void> {
    const { store } = this.deps;
    const id = ticketId(ticket);
    const prev = await store.get(id);
    pass.check();
    // Unchanged means the same `updatedAt` and, with a screen, the same text. GitHub tickets have no `updatedAt`, so the hash sees an edit. A ticket held as `screen_failed` is tried again.
    const unchanged = (row: TicketRow) => row.canonical.updatedAt === ticket.updatedAt && (!this.deps.screen || (screenHashOf(row) === contentHash(rawOf(ticket)) && !screenRetryDue(row, this.now())));
    if (!ctx.force && prev?.machineStatus && prev.machineStatus !== "validity_failed" && unchanged(prev)) return;
    await store.read(ticket);
    const at = this.now();
    // The acknowledge clock starts when the machine first saw the ticket, on the machine's own clock (the row's `createdAt` is the database's).
    if (!prev) await this.mergeClocks(id, { firstSeenAt: at.toISOString() });
    // The safety screen reads the ticket before anything else does. The machine holds a ticket that is not safe: it drafts, posts and cards nothing.
    // A person read a released ticket, and the intake read a `screened` one a moment ago. The machine keeps the hash of its text all the same, so the next unchanged ingest does not hold it again.
    // The `screened` skip holds only for the text that the screen read. A ticket with other text is screened here.
    const read = contentHash(rawOf(ticket));
    const trusted = ctx.released === true || ctx.screened?.hash === read;
    let screenHash: string | null = this.deps.screen && trusted ? read : null;
    if (this.deps.screen && !trusted) {
      const screened = await this.screenHold(ticket, ctx.repoPath, at, pass);
      screenHash = screened.hash;
      if (screened.held) return;
    }
    let refused: string | null = null;
    const done = async (status: string, assessment: Record<string, unknown>, drafts: Draft[]) => {
      pass.check();
      await store.appendAssessment(id, { at: at.toISOString(), ...assessment, ...(screenHash ? { screenHash } : {}), ...(refused ? { draftRefused: refused } : {}) });
      // Under the row lock: a draft being posted or already posted is never rewritten, and a new draft with the same id is dropped.
      await store.updateDrafts(id, (current) => {
        const keep = (current as unknown as Draft[]).filter((d) => d.status === "posting" || d.status === "posted");
        const added: Draft[] = [];
        for (const f of drafts) {
          if (!keep.some((k) => k.id === f.id)) added.push(f);
          // An assessment after one was posted is new information: a draft of its own, unless it says what the posted one said.
          else if (f.kind === "assessment" && !keep.some((k) => k.kind === "assessment" && k.text === f.text)) added.push({ ...f, id: `${f.id}:${keep.filter((k) => k.kind === "assessment").length + 1}` });
        }
        return [...keep, ...added] as unknown as Record<string, unknown>[];
      });
      // The machine's own links (an origin, the siblings it waits for, a floor) stay; only the repository link is replaced.
      const kept = ((await store.get(id))?.machineLinks ?? []).filter((l) => l.kind !== "repo");
      await store.setMachine(id, { status, ...(ctx.repoPath ? { links: [...kept, { kind: "repo", target: ctx.repoPath }] } : {}) });
    };
    const config = await this.deps.config(ctx.repoPath);
    const candidates = await this.deps.candidates((await this.withAssociation(ticket)).ticket, ctx.repoPath);
    const enrichment = await enrichTicket(ticket, { candidates, ...(this.deps.locate ? { locate: (text: string) => this.deps.locate!(ctx.repoPath, text) } : {}), lookbackDays: config.dedup.lookback_days }, at);
    const base = buildValidityContext(ticket, enrichment, candidates);
    pass.check();

    if (ctx.question) {
      const decline = await declineDraft(this.deps.reply, ticket.key, { ...base, replyPath: "question" }, (why) => (refused = why));
      return done("question", { outcome: "question" }, decline ? [decline] : []);
    }
    const validity = await checkValidity(this.deps.validity, ticket, enrichment, candidates);
    pass.check();
    if (!validity) return done("validity_failed", { outcome: "validity_failed" }, []);
    // The tool's own fact about the reporter settles that question; nothing else about validity has a fact.
    if (validity.recordId && this.deps.truth) await this.deps.truth.learned({ pack: "ticket_validity", recordId: validity.recordId, label: { reporter: { value: ticket.reporter !== null } }, kind: "fact", source: "ticket_fact", repoPath: ctx.repoPath }).catch(() => false);
    if (validity.outcome === "duplicate") return done("duplicate", { outcome: "duplicate", duplicateOf: validity.duplicateOf }, []);
    if (validity.outcome === "not_ours") return done("not_ours", { outcome: "not_ours" }, [notOursDraft(ticket.key, null)]);
    if (validity.outcome === "needs_info") {
      const bug = (ticket.type ?? "").toLowerCase() === "bug";
      if (bug && validity.criteriaMet === false && validity.reporterReachable === false) {
        return done("parked", { outcome: "parked", reason: "a bug that cannot be reproduced, with no reporter to ask" }, []);
      }
      await done("needs_info", { outcome: "needs_info", missing: validity.missing }, [needsInfoDraft(ticket.key, validity.missing)]);
      await this.mergeClocks(id, { needsInfoSince: at.toISOString() });
      return;
    }
    const record = await assessTicket({ decide: this.deps.assess.decide }, ticket, enrichment, validity, config, at, { candidates });
    pass.check();
    if (!record) return done("validity_failed", { outcome: "assess_failed" }, []);
    const { subScores: _kept, ...head } = record;
    const context: TicketContext = { ...base, assessment: { priority: record.priority, size: record.size, blastRadius: record.blastRadius, costOfDelay: record.costOfDelay, costOfDoing: record.costOfDoing, score: record.score } };
    const sized = await this.estimateSize(ticket, enrichment.files, candidates, config, ctx.repoPath, at);
    pass.check();
    // The diagram's `est_loc <= limit and reviewable?`: a sure estimate over the hard limit, or a sure "not reviewable", is a split; the scores are not asked.
    const splitWhy = sized ? splitReason(sized.decision, sized.limits) : null;
    const recommendation = splitWhy ? { action: "split" as const, reason: splitWhy } : await recommendWithDecision(this.deps.recommend, record, context);
    const drafts = [assessmentDraft(ticket.key, record, recommendation.action === "split" ? null : recommendation.action, sized?.decision.sure ? { estLoc: sized.decision.estLoc, estFiles: sized.decision.estFiles } : null)];
    if (recommendation.action === "decline") {
      const decline = await declineDraft(this.deps.reply, ticket.key, { ...context, replyPath: "recommended decline" }, (why) => (refused = why));
      if (decline) drafts.push(decline);
    }
    // A recommendation of `split` runs the decomposition loop: a valid split is a draft for a tap, none is a person's decision. Nothing is created here.
    let status = "assessed";
    let splitFailed: string | null = null;
    if (recommendation.action === "split" && this.deps.split) {
      const isPart = (prev?.machineLinks ?? []).some((l) => l.kind === "origin");
      const limits = sizeLimits(config.size);
      const looked = isPart
        ? null
        : await decompositionLoop(
            { decompose: (c) => this.deps.split!.decompose(c, ctx.repoPath), check: this.deps.split.check ? (c) => this.deps.split!.check!(c, ctx.repoPath) : null, bars: undefined },
            { origin: { title: ticket.title, text: ticket.description, criteria: [] }, files: enrichment.files.map((path) => ({ path })), limits },
          );
      // A split the check objects to makes no draft: a draft is one tap and shows no objection. A card's gate shows them.
      if (looked?.ok && !looked.objections) {
        drafts.push(splitDraft(ticket.key, looked.children));
        status = "split_proposed";
      } else {
        status = "needs_decision";
        splitFailed = !looked ? "this ticket is itself part of a split; a part is not split again" : looked.ok ? `no valid split after ${looked.rounds} rounds` : looked.reason;
      }
    }
    await done(status, { outcome: "workable", ...head, ...(splitFailed ? { split: { failed: splitFailed } } : {}), subScores: record.subScores, recommendation, ...(sized ? { sizeEstimate: { estLoc: sized.decision.estLoc, estFiles: sized.decision.estFiles, reviewable: !sized.decision.reviewableNo, confidence: sized.decision.confidence } } : {}) }, drafts);
    // A ticket already in the backlog keeps its rank in step with the new assessment (updated, never added).
    if (prev?.machineStatus === "scheduled" && this.deps.backlog) {
      pass.check();
      const updated = await this.deps.backlog.upsertFromSource(backlogInput(ticket, ctx.repoPath, record), { createIfMissing: false }).catch(() => null);
      if (updated) await store.setMachine(id, { status: "scheduled" });
    }
  }

  /** The `size_estimate` decision on the ticket, or null when none is wired or it failed (an unsure or failed estimate changes nothing). */
  private async estimateSize(ticket: CanonicalTicket, files: string[], candidates: Candidate[], config: FactoryConfig, repoPath: string | null, at: Date): Promise<{ decision: SizeDecision; limits: ReturnType<typeof sizeLimits> } | null> {
    const size = this.deps.size;
    if (!size) return null;
    try {
      const limits = sizeLimits(config.size);
      // Only the closed cards of the ticket's own candidates: what its audience may see. Their counted lines are looked up by id.
      const closed = candidates.filter((c) => c.kind === "closed");
      const counted = new Map((closed.length > 0 && size.counted ? await size.counted(closed.map((c) => c.id)).catch(() => []) : []).map((c) => [c.id, c]));
      const sizedCards: SizedCard[] = closed.map((c) => ({ ...c, diffAdded: counted.get(c.id)?.added ?? null, diffRemoved: counted.get(c.id)?.removed ?? null }));
      const similar = similarCards({ title: ticket.title, text: ticket.description, repo: repoPath }, sizedCards, { now: at, lookbackDays: config.dedup.lookback_days });
      const context = sizeContextOf({ title: ticket.title, text: ticket.description, criteria: [], files: files.map((path) => ({ path })), symbols: [], similar, limits });
      const answer = await size.decide(context, repoPath);
      const asked = PACKS.size_estimate;
      const { verdicts } = applyPolicy({ questions: asked.questions, policy: asked.policy }, answer, undefined);
      return { decision: sizeDecisionOf(answer, { sure: verdicts.est_loc === "proceed", reviewableSure: verdicts.reviewable === "proceed" }), limits };
    } catch (error) {
      console.warn(`ticket size: the estimate failed: ${error instanceof Error ? error.message : String(error)}`);
      return null;
    }
  }

  /**
   * A card or a backlog item carries the text that the store holds now. When the screen did not read that text, the machine refuses and starts the screen again.
   * The tap works once the screen has read the text. Without a screen, nothing is checked.
   */
  private requireScreened(row: TicketRow): void {
    if (!this.deps.screen || screenedNow(row)) return;
    void this.ingest(row.canonical, { repoPath: repoOf(row), question: row.machineStatus === "question", force: true }).catch((error: unknown) => console.warn(`ticket screen: the new read of ${row.key.slice(0, 80)} failed: ${error instanceof Error ? error.message : String(error)}`));
    throw new NotScreenedError(row.key);
  }

  /** Places the ticket in the shared backlog by its score, or updates its item. A tap. Nothing is written to the ticket. */
  async schedule(key: string): Promise<{ id: string; created: boolean }> {
    const row = await this.row(key);
    heldGuard(row);
    this.requireScreened(row);
    const last = [...row.assessments].reverse().find((a) => a.outcome === "workable");
    if (!last || !this.deps.backlog) throw new TicketRefusal("only a ticket assessed as workable goes to the backlog");
    const repo = row.machineLinks.find((l) => l.kind === "repo")?.target ?? null;
    // A ticket that waits on others (a split's sibling) waits on what each became: its card, or its backlog item. One that is neither yet is not scheduled first.
    const dependsOn: string[] = [];
    for (const target of row.machineLinks.filter((l) => l.kind === "depends_on").map((l) => l.target)) {
      const other = await this.deps.store.get(beside(row, target));
      const otherLast = other ? [...other.assessments].reverse().find((a) => a.outcome === "workable") : undefined;
      const id = other?.cardId ?? (other && otherLast ? (await this.deps.backlog.upsertFromSource(backlogInput(other.canonical, other.machineLinks.find((l) => l.kind === "repo")?.target ?? null, otherLast as unknown as AssessmentRecord), { createIfMissing: false }))?.id : undefined);
      if (!id) throw new TicketRefusal(`${target} is not in the backlog or a card yet: schedule it first`);
      dependsOn.push(id);
    }
    const placed = await this.deps.backlog.upsertFromSource(backlogInput(row.canonical, repo, last as unknown as AssessmentRecord, dependsOn, sourceOfRow(row, row.canonical)), { createIfMissing: true });
    if (!placed) throw new TicketRefusal("the backlog did not take the ticket");
    await this.deps.store.setMachine(row.id, { status: "scheduled" });
    await this.acknowledge(row.id);
    await this.learn(row, "schedule");
    return placed;
  }

  /** A backlog item that came from a ticket was declined: the decline reply is drafted on the ticket, behind a tap. Posts nothing. */
  async declineFromBacklog(sources: unknown[]): Promise<void> {
    for (const s of sources) {
      const id = ticketIdOfSource(s);
      if (!id || !namesTicket(id)) continue;
      const row = await this.deps.store.get(id);
      if (!row) continue;
      const last = [...row.assessments].reverse().find((a) => a.outcome === "workable") as unknown as AssessmentRecord | undefined;
      const empty = { linked: [], epic: null, recent: [], files: [], shortlist: [] };
      const base = buildValidityContext(row.canonical, empty, []);
      const context: TicketContext = last ? { ...base, assessment: { priority: last.priority, size: last.size, blastRadius: last.blastRadius, costOfDelay: last.costOfDelay, costOfDoing: last.costOfDoing, score: last.score } } : base;
      const draft = await declineDraft(this.deps.reply, row.key, { ...context, replyPath: "declined from the backlog" });
      if (!draft) continue;
      await this.deps.store.updateDrafts(row.id, (current) => {
        const ds = current as unknown as Draft[];
        const busy = ds.find((d) => d.id === draft.id && (d.status === "posting" || d.status === "posted"));
        return (busy ? ds : [...ds.filter((d) => d.id !== draft.id), draft]) as unknown as Record<string, unknown>[];
      });
    }
  }

  /**
   * A person reads a held ticket and lets it go on.
   * The decision behind the hold learns what the person said: every question that it answered yes to was wrong.
   * The machine marks the ticket released, so its card runs untrusted. The ticket then goes on to validity as an ingest that skips the screen.
   * `hash` is the hash that the person saw in `safety`. The machine refuses the release when it is not the hash of the held entry, or not the hash of the text it stores now.
   * The machine posts nothing.
   */
  async release(key: string, hash: string): Promise<TicketView> {
    const row = await this.row(key);
    if (row.machineStatus !== "held_safety") throw new NotHeldError(row.key);
    const held = lastHeld(row);
    if (hash !== held?.hash || hash !== contentHash(rawOf(row.canonical))) throw new SafetyChangedError(row.key);
    const repo = repoOf(row);
    const recordId = typeof held?.recordId === "string" ? held.recordId : null;
    if (recordId && this.deps.truth) {
      const asked = Object.keys(PACKS.ticket_safety.questions);
      const label = Object.fromEntries(((held?.reasons as unknown[] | undefined) ?? []).filter((r): r is string => typeof r === "string" && asked.includes(r)).map((q) => [q, { value: false }]));
      await this.deps.truth.learned({ pack: "ticket_safety", recordId, label, kind: "person", source: "safety_release", repoPath: repo }).catch(() => false);
    }
    await this.deps.store.setMachine(row.id, { links: [...row.machineLinks.filter((l) => l.kind !== "safety_released"), { kind: "safety_released", target: hash }] });
    await this.ingest(row.canonical, { repoPath: repo, question: false, force: true, released: true });
    return this.view(row.id);
  }

  /** A person reads a held ticket and puts it away. The machine writes nothing to the tracker, makes no draft and keeps no truth, because an archive does not say which question was right. */
  async archive(key: string): Promise<TicketView> {
    const row = await this.row(key);
    if (row.machineStatus !== "held_safety") throw new NotHeldError(row.key);
    await this.deps.store.setMachine(row.id, { status: "archived" });
    await this.acknowledge(row.id);
    return this.view(row.id);
  }

  async list(): Promise<TicketView[]> {
    return (await this.deps.store.list()).map(viewOf);
  }

  async view(key: string): Promise<TicketView> {
    return viewOf(await this.row(key));
  }

  /** Posts the draft the person saw (by its hash), and with `transition` moves the ticket too. A tap. */
  async approve(key: string, tap: { draft: string; hash: string; transition?: string }): Promise<void> {
    const row = await this.row(key);
    const draft = this.draftOf(row, tap.draft, tap.hash);
    if (draft.kind === "split") return this.approveSplit(row, draft, tap.hash);
    await this.post(row, draft, draft, tap.hash, tap.transition);
    await this.keep(row, draft, "sent", null);
  }

  /** Posts the person's own text in place of the draft's, through `postable()`, after the token check. A tap. */
  async edit(key: string, tap: { draft: string; hash: string; text: string; transition?: string }): Promise<void> {
    const row = await this.row(key);
    const draft = this.draftOf(row, tap.draft, tap.hash);
    if (draft.kind === "split") throw new TicketRefusal("a split cannot be edited: approve it as drawn, or ignore it");
    const edited = editDraft(draft, tap.text, this.now());
    if (!edited) throw new TicketRefusal("the text carries a token-shaped string and is not posted");
    await this.post(row, draft, edited, tap.hash, tap.transition);
    await this.keep(row, draft, "edited", edited.text);
  }

  async ignore(key: string, tap: { draft: string }): Promise<void> {
    const row = await this.row(key);
    const drafts = row.drafts as unknown as Draft[];
    const draft = drafts.find((d) => d.id === tap.draft);
    if (!draft) throw new TicketRefusal("no such draft on this ticket");
    await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === draft.id && (d.status === "waiting" || d.status === "edited") ? ignoreDraft(d, this.now()) : d)) as unknown as Record<string, unknown>[]);
    await this.acknowledge(row.id);
    await this.keep(row, draft, "ignored", null);
  }

  /** Makes one card from the ticket, with its link as the source and the assessment as lower-confidence hints. A tap. Nothing is written to the ticket. */
  async card(key: string): Promise<{ id: string }> {
    const row = await this.row(key);
    heldGuard(row);
    this.requireScreened(row);
    if (row.cardId) throw new TicketRefusal("this ticket already has a card");
    const read = await this.withAssociation(row.canonical);
    const t = read.ticket;
    const last = [...row.assessments].reverse().find((a) => a.outcome === "workable");
    const repo = row.machineLinks.find((l) => l.kind === "repo")?.target;
    // A ticket that depends on others needs a card for each first; its card waits on them (the dependency rule holds it).
    const deps = row.machineLinks.filter((l) => l.kind === "depends_on").map((l) => l.target);
    const cardIds: string[] = [];
    for (const d of deps) {
      const other = await this.deps.store.get(beside(row, d));
      if (!other?.cardId) throw new TicketRefusal(`${d} has no card yet: make it first`);
      cardIds.push(other.cardId);
    }
    const floor = row.machineLinks.find((l) => l.kind === "risk_floor")?.target;
    // Claimed under the row lock before the card exists: two taps, or a retry after a crash, cannot both make one.
    if (!(await this.deps.store.claimCard(row.id, this.now(), CARD_CLAIM_MS))) throw new TicketRefusal("this ticket already has a card, or one is being made for it");
    let card: { id: string };
    try {
      card = await this.deps.createCard({
      title: cardText(t.title),
      description: cardText(t.description),
      ...(repo ? { repoPath: repo } : {}),
      source: sourceOfRow(row, t),
      // Linked only to its own source: no Jira key is looked for in the text a stranger wrote.
      noJiraDetection: true,
      ...(t.reporter ? { reporter: { id: t.reporter.id, channel: t.tool } } : {}),
      ...(last ? { hints: { size: String(last.size), urgency: String(last.priority) } } : {}),
      ...(cardIds.length > 0 || floor ? { stack: { ...(cardIds.length > 0 ? { dependsOn: cardIds } : {}), ...(floor === "low" || floor === "medium" || floor === "high" ? { riskFloor: floor } : {}) } } : {}),
    } as NewTask, `ticket-card:${row.id}`);
    } catch (error) {
      await this.deps.store.releaseCard(row.id).catch(() => {});
      throw error;
    }
    await this.deps.store.setMachine(row.id, { cardId: card.id, status: "carded" });
    if (read.unread) await this.deps.record?.(card.id, "card.trust_unread", { note: "The author's association with this GitHub repository could not be read, so the card runs untrusted." }).catch(() => {});
    await this.acknowledge(row.id);
    await this.learn(row, "do_now");
    return card;
  }

  /**
   * The tap on a split draft: claimed as `posting` under the row lock with the hash the person saw, the children created once each (progress is kept, so a retry
   * goes on), then the origin is marked `epic`. A failure puts the draft back to `waiting` with what was made.
   */
  private async approveSplit(row: TicketRow, draft: Draft, hash: string): Promise<void> {
    heldGuard(row);
    if (draft.rev !== 2) throw new TicketRefusal("this split draft is from an older version: it has to be drafted again before it can be approved");
    let claimed = false;
    let held: unknown = null;
    await this.deps.store.updateDrafts(row.id, (current) => {
      const cur = (current as unknown as Draft[]).find((d) => d.id === draft.id);
      if (!cur || cur.rev !== 2 || (cur.status !== "waiting" && cur.status !== "edited") || draftHash(cur) !== hash) return current;
      claimed = true;
      held = cur.children;
      return (current as unknown as Draft[]).map((d) => (d.id === draft.id ? { ...d, status: "posting" as const } : d)) as unknown as Record<string, unknown>[];
    });
    if (!claimed) throw new TicketRefusal("the draft is already being posted, or it changed since you read it");
    // The children are the ones read under the lock, with the hash the person saw.
    const children = z.array(SplitChild).safeParse(held);
    try {
      if (!children.success) throw new TicketRefusal("the split draft holds no readable children");
      this.childTexts(row.canonical, children.data, new Map());
      await this.splitChildren(row.id, children.data, { id: draft.id, draft: draft.id });
    } catch (error) {
      await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === draft.id && d.status === "posting" ? { ...d, status: "waiting" as const } : d)) as unknown as Record<string, unknown>[]);
      throw error instanceof TicketRefusal ? error : new TicketRefusal(`a child ticket could not be created, so the split stopped part way; approve again to go on: ${error instanceof Error ? error.message.slice(0, 200) : "unknown error"}`);
    }
    const at = this.now().toISOString();
    await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === draft.id ? { ...d, status: "posted" as const, history: [...d.history, { at, did: "posted" as const, from: d.text }] } : d)) as unknown as Record<string, unknown>[]);
    await this.acknowledge(row.id);
  }

  /** The texts of every child, each made postable; the whole split is refused (nothing created) when one carries a token-shaped string. Titles and bodies are model-written. */
  private childTexts(origin: CanonicalTicket, children: SplitChild[], keys: Map<number, string>): Array<{ title: string; body: string }> {
    return children.map((c, i) => {
      const parts = [`Part ${i + 1} of ${children.length} of ${origin.key}.`, c.goal, ...c.acceptance_criteria.map((a) => `- ${a}`), ...(c.depends_on.length > 0 ? [`After: ${c.depends_on.map((p) => keys.get(p) ?? `part ${p}`).join(", ")}`] : []), ...splitOutline(children, i + 1)];
      if ([c.title, ...parts].some((t) => carriesSecret(t))) throw new TicketRefusal("a child's text carries a token-shaped string: the split is not made");
      return { title: postable(c.title, 200), body: parts.map((t, j) => (j === 0 || t.startsWith("After: ") ? t : postable(t, 1000))).join("\n") };
    });
  }

  /**
   * Creates a split's children in the tracker of `originKey`, in dependency order, once each under the split's id (`split.id`: a draft's id or a card gate's id): what was
   * made is kept as links on the origin, so a retry makes only the rest. Then each child is read back, linked to its origin, its siblings and the risk floor, and assessed
   * as any ticket; the origin becomes `epic` and one comment lists the keys. Only a person's tap reaches this.
   */
  async splitChildren(originKey: string, children: SplitChild[], split: { id: string; draft?: string; floor?: "low" | "medium" | "high" }): Promise<{ keys: string[] }> {
    const row = await this.row(originKey);
    // A held or archived origin makes no child in the tracker.
    heldGuard(row);
    const origin = row.canonical;
    const port = this.deps.port(origin.tool, row.site);
    const prefix = `${split.id}:`;
    // A child of an untrusted origin (a stranger's ticket, or a released one) carries text from it. The child runs untrusted too. An unread association counts as untrusted.
    const inherit: Inherit = { released: row.machineLinks.find((l) => l.kind === "safety_released")?.target ?? null, untrusted: trustOf({ source: sourceOfRow(row, (await this.withAssociation(origin)).ticket) }) === "untrusted" };
    // A card-less split: the floor is the origin's assessed blast radius, never below medium (a card's split passes its own).
    const lastBlast = (row.assessments.at(-1) as { blastRadius?: unknown } | undefined)?.blastRadius;
    const floor: "low" | "medium" | "high" = split.floor ?? (lastBlast === "high" ? "high" : "medium");
    let links = [...row.machineLinks];
    const made = new Map<number, string>();
    for (const l of links) if (l.kind === "split_part" && l.target.startsWith(prefix)) {
      const [n, key] = l.target.slice(prefix.length).split(":");
      if (n && key) made.set(Number(n), key);
    }
    this.childTexts(origin, children, made);
    const order = children.map((c, i) => ({ c, n: i + 1 })).sort((a, b) => a.c.order - b.c.order || a.n - b.n);
    for (const { c, n } of order) {
      if (made.has(n)) continue;
      const text = this.childTexts(origin, children, made)[n - 1]!;
      const created = await port.create(origin, text, origin.tool === "github" && this.deps.intakeLabel ? { labels: [this.deps.intakeLabel] } : {});
      made.set(n, created.key);
      links = [...links, { kind: "split_part", target: `${prefix}${n}:${created.key}` }, { kind: "child", target: created.key }];
      await this.deps.store.setMachine(row.id, { links });
      // Linked now, from what `create` returned: a tracker that cannot read a child back by key must not leave it unlinked.
      await this.linkChild(row, created, text, n, children, made, floor, links.find((l) => l.kind === "repo")?.target ?? null, inherit);
      if (split.draft) {
        const list = [...made].map(([m, key]) => ({ n: m, key })).sort((a, b) => a.n - b.n);
        await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === split.draft ? { ...d, created: list } : d)) as unknown as Record<string, unknown>[]);
      }
    }
    const keys = children.map((_, i) => made.get(i + 1)!);
    if (!links.some((l) => l.kind === "split_done" && l.target === split.id)) {
      const repo = links.find((l) => l.kind === "repo")?.target ?? null;
      const texts = this.childTexts(origin, children, made);
      // Every child is linked (all its dependencies now known) before the split counts as done; a failure here leaves it undone and a retry links the rest.
      for (const [i, c] of children.entries()) await this.linkChild(row, { key: keys[i]!, permalink: "" }, texts[i]!, i + 1, children, made, floor, repo, inherit);
      for (const [i] of children.entries()) {
        const child = await this.deps.store.get(beside(row, keys[i]!));
        if (!child || !child.machineLinks.some((l) => l.kind === "origin" && l.target === row.key)) throw new Error(`child ${keys[i]} is not linked to its origin`);
      }
      for (const [i] of children.entries()) {
        const child = (await this.deps.store.get(beside(row, keys[i]!)))!;
        await this.ingest(child.canonical, { repoPath: repo, question: false, force: true }).catch((error: unknown) => console.warn(`ticket split: child ${keys[i]} was not assessed: ${error instanceof Error ? error.message : String(error)}`));
      }
      await this.deps.store.setMachine(row.id, { status: "epic", links: [...links, { kind: "split_done", target: split.id }] });
      await port.comment(row.key, `Split into: ${keys.join(", ")}.`).catch(() => {});
    }
    return { keys };
  }

  /** Stores a created child (a row built from what `create` returned, never read back) and writes its links: origin, the siblings it waits for, the floor and the repository. */
  private async linkChild(originRow: TicketRow, created: { key: string; permalink: string }, text: { title: string; body: string }, n: number, children: SplitChild[], made: Map<number, string>, floor: "low" | "medium" | "high", repo: string | null, inherit: Inherit): Promise<void> {
    const at = this.now().toISOString();
    const origin = originRow.canonical;
    const existing = await this.deps.store.get(beside(originRow, created.key));
    if (!existing) {
      await this.deps.store.read({
        tool: origin.tool, id: created.key, key: created.key, title: text.title.slice(0, 200), description: cardText(text.body), type: null, status: null, priority: null, reporter: origin.reporter, assignee: null,
        labels: origin.tool === "github" && this.deps.intakeLabel ? [this.deps.intakeLabel] : [], components: [], links: { blocks: [], duplicates: [], epic: null }, comments: [], attachments: [], sprint: null,
        dueAt: null, createdAt: at, updatedAt: at, permalink: created.permalink || origin.permalink, ...(originRow.site ? { site: originRow.site } : {}),
      } as CanonicalTicket);
    }
    const c = children[n - 1]!;
    await this.deps.store.setMachine(beside(originRow, created.key), { links: [{ kind: "origin", target: originRow.key }, ...c.depends_on.flatMap((p) => (made.get(p) ? [{ kind: "depends_on", target: made.get(p)! }] : [])), { kind: "risk_floor", target: floor }, ...(repo ? [{ kind: "repo", target: repo }] : []),
      // A child of a ticket that a person released has text that the release covered. It carries the release, with the target of the origin, so its card runs untrusted like the card of the origin.
      ...(inherit.released !== null ? [{ kind: "safety_released", target: inherit.released }] : []),
      // A child of an origin that runs untrusted has text that came from it. Its card runs untrusted too, released or not.
      ...(inherit.untrusted ? [{ kind: "untrusted_origin", target: originRow.key }] : [])] });
  }

  /** The ticket a card came from, when the store holds that ticket with this card as its own: what lets a card's split create tickets. Null for every other card. */
  async ticketOfCard(task: { id: string; source?: unknown; sources?: unknown }): Promise<{ tool: string; key: string } | null> {
    const id = ticketIdOfSource(task.source ?? (Array.isArray(task.sources) ? task.sources[0] : null));
    if (!id) return null;
    const row = await this.deps.store.get(id);
    return row && row.cardId === task.id ? { tool: row.canonical.tool, key: row.id } : null;
  }

  /** What a backlog item that came from a ticket carries onto its card when it is promoted: the risk floor its split set. Empty for any other item. */
  async stackOfSources(sources: unknown[]): Promise<{ riskFloor?: "low" | "medium" | "high" }> {
    for (const src of sources) {
      const id = ticketIdOfSource(src);
      if (!id || !namesTicket(id)) continue;
      const floor = (await this.deps.store.get(id))?.machineLinks.find((l) => l.kind === "risk_floor")?.target;
      if (floor === "low" || floor === "medium" || floor === "high") return { riskFloor: floor };
    }
    return {};
  }

  /** How many tickets sit above a card's own ticket in a chain of splits (0 for a card whose ticket is not a part): a child ticket's card is as deep as its lineage, though its card has no `splitFrom`. */
  async originHops(task: { id: string; source?: unknown; sources?: unknown }): Promise<number> {
    const own = await this.ticketOfCard(task);
    let hops = 0;
    let key: string | null = own?.key ?? null;
    while (key && hops < 10) {
      const row: TicketRow | null = await this.deps.store.get(key);
      const origin = row?.machineLinks.find((l) => l.kind === "origin")?.target ?? null;
      if (!row || !origin) break;
      hops += 1;
      key = beside(row, origin);
    }
    return hops;
  }

  private async row(key: string): Promise<TicketRow> {
    const row = await this.deps.store.get(parseTicketKey(key));
    if (!row) throw new TicketNotFound(key);
    return row;
  }

  private draftOf(row: TicketRow, id: string, hash: string): Draft {
    const draft = (row.drafts as unknown as Draft[]).find((d) => d.id === id);
    if (!draft) throw new TicketRefusal("no such draft on this ticket");
    if (draft.status === "posting") throw new TicketRefusal("the draft is being posted right now");
    if (draft.status === "posted" || draft.status === "ignored") throw new TicketRefusal(`the draft is already ${draft.status}`);
    if (draftHash(draft) !== hash) throw new TicketRefusal("the draft changed since you read it: read it again");
    return draft;
  }

  /** Posts `to` in place of `before`. The draft is marked `posting` by a conditional change under the row lock BEFORE the port is called (only a waiting or edited draft with the hash the person saw can move), `posted` after; a failed post puts it back. Two taps in flight post once. */
  private async post(row: TicketRow, before: Draft, to: Draft, hash: string, transition: string | undefined): Promise<void> {
    heldGuard(row);
    if (transition !== undefined && row.canonical.tool === "github") throw new TicketRefusal("a GitHub issue has no transition the machine makes: approve without one");
    if (carriesSecret(to.text)) throw new TicketRefusal("the text carries a token-shaped string and is not posted");
    const port = this.deps.port(row.canonical.tool, row.site);
    let claimed = false;
    await this.deps.store.updateDrafts(row.id, (current) => {
      const ds = current as unknown as Draft[];
      const cur = ds.find((d) => d.id === before.id);
      if (!cur || (cur.status !== "waiting" && cur.status !== "edited") || draftHash(cur) !== hash) return current;
      claimed = true;
      return ds.map((d) => (d.id === before.id ? { ...to, status: "posting" as const } : d)) as unknown as Record<string, unknown>[];
    });
    if (!claimed) throw new TicketRefusal("the draft is already being posted, or it changed since you read it");
    try {
      await port.comment(row.key, to.text);
    } catch (error) {
      await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === before.id && d.status === "posting" ? before : d)) as unknown as Record<string, unknown>[]);
      throw error;
    }
    // The comment is out: the draft is posted whatever the transition does next, so a second tap cannot post it again.
    const at = this.now().toISOString();
    await this.deps.store.updateDrafts(row.id, (current) => (current as unknown as Draft[]).map((d) => (d.id === before.id ? { ...d, status: "posted" as const, history: [...to.history, { at, did: "posted" as const, from: before.text }] } : d)) as unknown as Record<string, unknown>[]);
    if (before.kind === "park") await this.deps.store.setMachine(row.id, { status: "parked" });
    if (transition !== undefined) {
      try {
        await port.transition(row.key, transition);
      } catch {
        throw new TicketRefusal("the comment was posted, but the transition did not happen: make it in the ticket's own tool");
      }
    }
    await this.acknowledge(row.id);
  }

  /** What was done to a draft is kept with it (sent as drafted, edited with the text before and after, ignored), and a person's taking or leaving a recommendation is ground truth. Never throws: a truth is a bonus. */
  private async keep(row: TicketRow, draft: Draft, did: "sent" | "edited" | "ignored", final: string | null): Promise<void> {
    try {
      await this.deps.truth?.draft({ key: row.key, draft: draft.id, kind: draft.kind, did, original: draft.original ?? draft.text, final, at: this.now().toISOString(), repoPath: repoOf(row) });
      if (did === "ignored") return;
      const chosen = draft.kind === "decline" ? "decline" : draft.kind === "park" ? "needs_decision" : null;
      if (chosen) await this.learn(row, chosen);
    } catch (error) {
      console.warn(`ticket truth: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  /** The label of what the person chose, on the `ticket_recommend` record behind the recommendation: confirmed when it is what was recommended, an override when not. No record (the rule decided, no engine ran) labels nothing. */
  private async learn(row: TicketRow, chosen: string): Promise<void> {
    try {
      const last = [...row.assessments].reverse().find((a) => a.outcome === "workable") as { recommendation?: { action?: string; recordId?: string } } | undefined;
      const recordId = last?.recommendation?.recordId;
      if (!recordId || !this.deps.truth) return;
      await this.deps.truth.learned({ pack: "ticket_recommend", recordId, label: { action: { choice: chosen } }, kind: "person", source: last?.recommendation?.action === chosen ? "ticket_confirmed" : "ticket_override", repoPath: repoOf(row) });
    } catch (error) {
      console.warn(`ticket truth: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  private async mergeClocks(key: string, patch: Record<string, unknown>): Promise<void> {
    const row = await this.deps.store.get(key);
    if (row) await this.deps.store.setClocks(key, { ...row.clocks, ...patch });
  }

  /** A person tapped: the acknowledge clock stops. */
  private async acknowledge(key: string): Promise<void> {
    const row = await this.deps.store.get(key);
    if (row && !row.clocks.acknowledgedAt) await this.mergeClocks(key, { acknowledgedAt: this.now().toISOString() });
  }

  /** Computes every ticket's clocks, keeps them on the ticket (the board shows an overdue one), and drafts what an overdue waiting clock leads to: a reminder, then a park. A clock posts nothing and approves nothing. */
  async sweepClocks(now: Date = this.now()): Promise<Array<{ key: string; overdue: string[] }>> {
    return this.tracked(this.sweep(now, this.fence.pass()));
  }

  private async sweep(now: Date, pass: Pass): Promise<Array<{ key: string; overdue: string[] }>> {
    const out: Array<{ key: string; overdue: string[] }> = [];
    for (const row of await this.deps.store.list()) {
      const repo = row.machineLinks.find((l) => l.kind === "repo")?.target ?? null;
      const config = (await this.deps.config(repo)).tickets;
      if (pass.ended) break;
      const last = [...row.assessments].reverse().find((a) => a.outcome === "workable") as { priority?: "P0" | "P1" | "P2" | "P3" } | undefined;
      const since = typeof row.clocks.needsInfoSince === "string" ? new Date(row.clocks.needsInfoSince) : null;
      const clocks = ticketClocks({ firstSeenAt: typeof row.clocks.firstSeenAt === "string" ? new Date(row.clocks.firstSeenAt) : row.createdAt, acknowledgedAt: typeof row.clocks.acknowledgedAt === "string" ? new Date(row.clocks.acknowledgedAt) : null, priority: last?.priority ?? null, status: row.machineStatus, needsInfoSince: since, updatedAt: activityOf(row) }, now, config);
      const overdue = clocks.filter((c) => c.overdue).map((c) => c.name);
      const drafts = row.drafts as unknown as Draft[];
      const missing = ([...row.assessments].reverse().find((a) => a.outcome === "needs_info")?.missing as string[] | undefined) ?? [];
      const add: Draft[] = [];
      if (overdue.includes("needs_info_reminder") && !drafts.some((d) => d.kind === "reminder")) add.push(reminderDraft(row.key, missing));
      if (overdue.includes("needs_info_park") && !drafts.some((d) => d.kind === "park")) add.push(parkDraft(row.key));
      if (add.length) await this.deps.store.updateDrafts(row.id, (current) => [...current, ...add.filter((a) => !(current as unknown as Draft[]).some((d) => d.id === a.id))] as unknown as Record<string, unknown>[]);
      await this.mergeClocks(row.id, { computed: clocks.map((c) => ({ name: c.name, dueAt: c.dueAt.toISOString(), overdue: c.overdue })), overdue });
      if (overdue.length) out.push({ key: row.key, overdue });
    }
    return out;
  }
}

/** The last time the tool says the ticket changed; the row's own `updated_at` moves with every clock the machine writes, so it dates nothing. */
function activityOf(row: TicketRow): Date {
  const at = new Date(row.canonical.updatedAt ?? "");
  return Number.isNaN(at.getTime()) ? row.createdAt : at;
}

/** The backlog item for a ticket: its five urgency sub-scores as the scores, its size, and its ticket as the source. */
function backlogInput(t: CanonicalTicket, repo: string | null, r: AssessmentRecord, dependsOn: string[] = [], source: TaskSource = sourceOf(t)): BacklogAddInput {
  const v = (k: "who" | "what" | "impact" | "time" | "demand") => Math.min(3, Math.max(1, r.subScores[k].value));
  return {
    title: t.title.slice(0, 300),
    text: t.description.slice(0, 4000),
    sources: [source],
    repo,
    scores: { who: v("who"), what: v("what"), impact: v("impact"), time: v("time"), demand: v("demand") },
    size: r.size,
    dependsOn,
  };
}

/** The tracker project children are created in: a Jira key's project, a GitHub key's `owner/repo` (the adapters parse the same from the origin's key). */
export function splitTargetOf(key: string): string | null {
  if (JIRA_KEY.test(key)) return key.slice(0, key.lastIndexOf("-"));
  const gh = GITHUB_KEY.exec(key);
  return gh ? `${gh[1]}/${gh[2]}` : null;
}

/** The statuses that keep a ticket from a card, the backlog and a post. The screen holds the ticket, or a person archived it after they read it held. Only a change to its text, which the screen reads again, takes it out. */
const holding = (status: string | null | undefined): boolean => status === "held_safety" || status === "archived";

/** Refuses a tap on a ticket that the safety screen holds, or that a person archived for it. */
function heldGuard(row: TicketRow): void {
  if (holding(row.machineStatus)) throw new HeldSafetyError(row.key);
}

/**
 * The lookups of the pipeline by the source of a card. They are the second line of the screen, at the one place where every card is made.
 * `sourceHeld` is true while the ticket behind the source is held or archived.
 * It is `site_required` for a bare Jira key that two sites hold. The machine cannot tell which ticket the source names, so it holds the source.
 * `sourceReleased` is true while a person has released it. The card then runs untrusted, whatever made it: a tap or an auto intake.
 */
export function sourceLookups(store: Pick<TicketStore, "get">): { sourceHeld: (source: TaskSource | null) => Promise<boolean | "site_required">; sourceReleased: (source: TaskSource | null) => Promise<boolean> } {
  return {
    sourceHeld: async (source) => {
      const id = ticketIdOfSource(source);
      if (id === null) return false;
      try {
        return holding((await store.get(id))?.machineStatus);
      } catch (error) {
        // Fail closed: a key that two sites hold names no one ticket.
        if (error instanceof SiteRequiredError) return "site_required";
        throw error;
      }
    },
    sourceReleased: async (source) => {
      const id = ticketIdOfSource(source);
      if (id === null) return false;
      try {
        return (await store.get(id))?.machineLinks.some((l) => l.kind === "safety_released") ?? false;
      } catch (error) {
        // `sourceHeld` holds this source, so nothing reads the release of a key that two sites hold.
        if (error instanceof SiteRequiredError) return false;
        throw error;
      }
    },
  };
}

const lastHeld = (row: TicketRow) => [...row.assessments].reverse().find((a) => a.outcome === "held_safety");

/** The hash of the text that the screen read last: the hash of a held entry, else the one that the last assessment kept. It is undefined for a ticket that nobody screened. */
function screenHashOf(row: TicketRow): string | undefined {
  for (const a of [...row.assessments].reverse()) {
    const h = a.outcome === "held_safety" ? a.hash : a.screenHash;
    if (typeof h === "string") return h;
  }
  return undefined;
}

/** True while the text that the store holds is the text that the screen read last. */
const screenedNow = (row: TicketRow): boolean => screenHashOf(row) === contentHash(rawOf(row.canonical));

/** True for a ticket that the machine holds only because the screen could not answer. */
const screenFailedOn = (row: TicketRow): boolean => row.machineStatus === "held_safety" && ((lastHeld(row)?.reasons as unknown[] | undefined) ?? []).includes("screen_failed");

/** A ticket held for a failed screen is tried again, whatever its text. It is not tried before `SCREEN_RETRY_MS` after the hold, which is the `at` of the held entry. */
function screenRetryDue(row: TicketRow, now: Date): boolean {
  if (!screenFailedOn(row)) return false;
  const at = new Date(String(lastHeld(row)?.at ?? ""));
  return Number.isNaN(at.getTime()) || now.getTime() - at.getTime() >= SCREEN_RETRY_MS;
}

/** Why the screen holds the ticket, from its last held entry, while its status is `held_safety`. */
function safetyOf(row: TicketRow): TicketSafety | null {
  if (row.machineStatus !== "held_safety") return null;
  const held = lastHeld(row);
  const parsed = TicketSafety.safeParse({ verdict: held?.verdict, reasons: held?.reasons, hash: held?.hash });
  return parsed.success ? parsed.data : null;
}

function viewOf(row: TicketRow): TicketView {
  return { id: row.id, key: row.key, site: row.site, canonical: row.canonical, status: row.machineStatus, assessments: row.assessments, drafts: (row.drafts as unknown as Draft[]).map((d) => ({ ...d, hash: draftHash(d) })), cardId: row.cardId, clocks: row.clocks, splitTarget: splitTargetOf(row.key), repo: row.machineLinks.find((l) => l.kind === "repo")?.target ?? null, safety: safetyOf(row) };
}
void (null as unknown as AssessAnswer);
