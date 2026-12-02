// Postgres implementation of the ticket store: the tickets table, one row per key and Jira site, by plain SQL. A read refreshes only `canonical`.
import type { CanonicalTicket } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import { SiteRequiredError } from "../../application/jira.ts";
import type { TicketRow, TicketStore } from "../../application/tickets.ts";
import { issueId, parseIssueId, siteOfTicket } from "../../domain/jira-site.ts";

interface Raw {
  key: string;
  site: string;
  canonical: CanonicalTicket;
  assessments: TicketRow["assessments"];
  card_id: string | null;
  drafts: TicketRow["drafts"];
  clocks: TicketRow["clocks"];
  machine_status: string | null;
  machine_links: TicketRow["machineLinks"];
  created_at: Date;
  updated_at: Date;
}

const COLUMNS = "key, site, canonical, assessments, card_id, drafts, clocks, machine_status, machine_links, created_at, updated_at";

const rowOf = (r: Raw): TicketRow => ({ id: r.site ? issueId(r.site, r.key) : r.key, key: r.key, site: r.site || null, canonical: r.canonical, assessments: r.assessments, cardId: r.card_id, drafts: r.drafts, clocks: r.clocks, machineStatus: r.machine_status, machineLinks: r.machine_links, createdAt: r.created_at, updatedAt: r.updated_at });

export class PgTicketStore implements TicketStore {
  constructor(private readonly db: DataSource) {}

  async read(ticket: CanonicalTicket): Promise<TicketRow> {
    const site = siteOfTicket(ticket) ?? "";
    // A row from before sites whose permalink named none becomes this site's, so it is not read a second time beside itself.
    if (site) await this.db.query("update tickets set site = $2 where key = $1 and site = '' and not exists (select 1 from tickets t where t.key = $1 and t.site = $2)", [ticket.key, site]);
    const [row] = (await this.db.query(
      `insert into tickets (key, site, canonical) values ($1, $2, $3)
       on conflict (key, site) do update set canonical = excluded.canonical, updated_at = now()
       returning ${COLUMNS}`,
      [ticket.key, site, JSON.stringify(ticket)],
    )) as Raw[];
    return rowOf(row!);
  }

  async get(id: string): Promise<TicketRow | null> {
    const found = await this.named(id);
    if (!found) return null;
    const [row] = (await this.db.query(`select ${COLUMNS} from tickets where key = $1 and site = $2`, found)) as Raw[];
    return row ? rowOf(row) : null;
  }

  /** The key and site an id names. A bare key is the one row that has it; several rows are a person's to tell apart. */
  private async named(id: string): Promise<[string, string] | null> {
    const parsed = parseIssueId(id);
    if (parsed?.site) return [parsed.key, parsed.site];
    const rows = (await this.db.query("select site from tickets where key = $1 order by site", [id])) as Array<{ site: string }>;
    if (rows.length > 1) throw new SiteRequiredError(rows.map((r) => r.site || "no site"));
    return rows[0] ? [id, rows[0].site] : null;
  }

  async list(): Promise<TicketRow[]> {
    return ((await this.db.query(`select ${COLUMNS} from tickets order by created_at, key, site`)) as Raw[]).map(rowOf);
  }

  async setMachine(id: string, change: { status?: string | null; links?: Array<{ kind: string; target: string }>; cardId?: string | null }): Promise<void> {
    const named = await this.named(id);
    if (!named) return;
    await this.db.query(
      `update tickets set
         machine_status = case when $2::boolean then $3 else machine_status end,
         machine_links = case when $4::boolean then $5::jsonb else machine_links end,
         card_id = case when $6::boolean then $7 else card_id end,
         card_claimed_at = case when $6::boolean then null else card_claimed_at end,
         updated_at = now()
       where key = $1 and site = $8`,
      [named[0], change.status !== undefined, change.status ?? null, change.links !== undefined, JSON.stringify(change.links ?? []), change.cardId !== undefined, change.cardId ?? null, named[1]],
    );
  }

  /** One conditional statement, so the row lock decides: true for exactly one of two simultaneous callers, and only while the ticket has no card and no claim younger than `ttlMs`. */
  async claimCard(id: string, now: Date, ttlMs: number): Promise<boolean> {
    const named = await this.named(id);
    if (!named) return false;
    const rows = (await this.db.query(
      "update tickets set card_claimed_at = $2 where key = $1 and site = $4 and card_id is null and (card_claimed_at is null or card_claimed_at < $3) returning key",
      [named[0], now, new Date(now.getTime() - ttlMs), named[1]],
    )) as unknown[][] | unknown[];
    // typeorm's raw update returns [rows, count]
    const found = Array.isArray(rows[0]) ? (rows[0] as unknown[]) : rows;
    return found.length > 0;
  }

  async releaseCard(id: string): Promise<void> {
    const named = await this.named(id);
    if (named) await this.db.query("update tickets set card_claimed_at = null where key = $1 and site = $2 and card_id is null", named);
  }

  async appendAssessment(id: string, entry: Record<string, unknown>): Promise<void> {
    const named = await this.named(id);
    if (!named) return;
    // The history keeps the last 20 entries, oldest first.
    await this.db.query(
      `update tickets set assessments = (select coalesce(jsonb_agg(e order by n), '[]'::jsonb) from (select e, n from jsonb_array_elements(assessments || $2::jsonb) with ordinality as t(e, n) order by n desc limit 20) s), updated_at = now() where key = $1 and site = $3`,
      [named[0], JSON.stringify([entry]), named[1]],
    );
  }

  async setDrafts(id: string, drafts: Record<string, unknown>[]): Promise<void> {
    const named = await this.named(id);
    if (named) await this.db.query("update tickets set drafts = $2::jsonb, updated_at = now() where key = $1 and site = $3", [named[0], JSON.stringify(drafts), named[1]]);
  }

  /** Changes the drafts under a row lock: `change` sees the drafts as they are now and answers the drafts to keep (the same list to change nothing). */
  async updateDrafts(id: string, change: (drafts: Record<string, unknown>[]) => Record<string, unknown>[]): Promise<void> {
    const named = await this.named(id);
    if (!named) return;
    await this.db.transaction(async (tx) => {
      const [row] = (await tx.query("select drafts from tickets where key = $1 and site = $2 for update", named)) as Array<{ drafts: Record<string, unknown>[] }>;
      if (!row) return;
      const next = change(row.drafts);
      if (next !== row.drafts) await tx.query("update tickets set drafts = $2::jsonb, updated_at = now() where key = $1 and site = $3", [named[0], JSON.stringify(next), named[1]]);
    });
  }

  async setClocks(id: string, clocks: Record<string, unknown>): Promise<void> {
    const named = await this.named(id);
    if (named) await this.db.query("update tickets set clocks = $2::jsonb, updated_at = now() where key = $1 and site = $3", [named[0], JSON.stringify(clocks), named[1]]);
  }
}
