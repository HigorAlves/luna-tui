// Postgres implementation of the inbox's store, and the ticket facts it reads beside the rows: each ticket's last event, what holds it, and the Jira moves.
import type { Notice } from "@hardness/contracts";
import type { DataSource } from "typeorm";

import { type InboxStore, MARK_DAYS, NOTICE_DAYS, type NoticeCursor } from "../../application/inbox-store.ts";
import type { InboxMark } from "../../domain/inbox.ts";
import type { InboxSource } from "../../domain/inbox-notices.ts";

interface MarkRow {
  key: string;
  episode: string;
  snoozed_until: Date | null;
  done_at: Date | null;
  seen_at: Date | null;
  rev: number;
}
const markOf = (r: MarkRow): InboxMark => ({ episode: r.episode, snoozedUntil: r.snoozed_until, doneAt: r.done_at, seenAt: r.seen_at, rev: r.rev });

interface NoticeRow {
  id: string;
  kind: Notice["kind"];
  entity: Notice["ref"]["entity"];
  ref_id: string;
  at: Date;
  seen_at: Date | null;
}
const noticeOf = (r: NoticeRow): Notice => ({ id: r.id, kind: r.kind, ref: { entity: r.entity, id: r.ref_id }, at: r.at.toISOString(), seenAt: r.seen_at?.toISOString() ?? null });

const MARK_COLUMNS = "key, episode, snoozed_until, done_at, seen_at, rev";

export class PgInboxStore implements InboxStore {
  constructor(private readonly db: DataSource) {}

  async marks(): Promise<Map<string, InboxMark>> {
    return new Map(((await this.db.query(`select ${MARK_COLUMNS} from inbox_marks`)) as MarkRow[]).map((r) => [r.key, markOf(r)]));
  }

  async mark(key: string, mark: Omit<InboxMark, "rev">, ifRev: number): Promise<InboxMark | null> {
    const values = [key, mark.episode, mark.snoozedUntil, mark.doneAt, mark.seenAt];
    if (ifRev === 0) {
      const made = (await this.db.query(`insert into inbox_marks (key, episode, snoozed_until, done_at, seen_at) values ($1, $2, $3, $4, $5) on conflict (key) do nothing returning ${MARK_COLUMNS}`, values)) as MarkRow[];
      return made[0] ? markOf(made[0]) : null;
    }
    // An UPDATE ... RETURNING answers [rows, affected] on this driver.
    const [rows] = (await this.db.query(`update inbox_marks set episode = $2, snoozed_until = $3, done_at = $4, seen_at = $5, rev = rev + 1, updated_at = now() where key = $1 and rev = $6 returning ${MARK_COLUMNS}`, [...values, ifRev])) as [MarkRow[], number];
    return rows[0] ? markOf(rows[0]) : null;
  }

  async conditions(): Promise<Map<string, Date>> {
    return new Map(((await this.db.query("select id, entered_at from inbox_conditions")) as Array<{ id: string; entered_at: Date }>).map((r) => [r.id, r.entered_at]));
  }

  async baseline(): Promise<Set<InboxSource>> {
    return new Set(((await this.db.query("select source from inbox_baseline")) as Array<{ source: InboxSource }>).map((r) => r.source));
  }

  async settle({ entered, left, notices, at, baseline = [] }: Parameters<InboxStore["settle"]>[0]): Promise<number> {
    if (entered.length === 0 && left.length === 0 && notices.length === 0 && baseline.length === 0) return 0;
    return this.db.transaction(async (tx) => {
      if (baseline.length > 0) await tx.query("insert into inbox_baseline (source, at) select s, $2 from unnest($1::text[]) as s on conflict (source) do nothing", [baseline, at]);
      if (left.length > 0) await tx.query("delete from inbox_conditions where id = any($1)", [left]);
      if (entered.length > 0) await tx.query("insert into inbox_conditions (id, entered_at) select * from unnest($1::text[], $2::timestamptz[]) on conflict (id) do nothing", [entered.map((e) => e.id), entered.map((e) => e.at)]);
      if (notices.length === 0) return 0;
      const made = (await tx.query(
        `insert into notices (kind, entity, ref_id, episode, at) select k, e, r, p, (select greatest($5::timestamptz, max(at) + interval '1 millisecond') from notices) from unnest($1::text[], $2::text[], $3::text[], $4::text[]) as n(k, e, r, p) on conflict (kind, entity, ref_id, episode) do nothing returning id`,
        [notices.map((n) => n.kind), notices.map((n) => n.ref.entity), notices.map((n) => n.ref.id), notices.map((n) => n.episode), at],
      )) as unknown[];
      return made.length;
    });
  }

  async notices(after: NoticeCursor | null, limit: number): Promise<Notice[]> {
    return ((await this.db.query("select id, kind, entity, ref_id, at, seen_at from notices where $1::timestamptz is null or at > $1 or ($2::uuid is not null and at = $1 and id > $2) order by at, id limit $3", [after?.at ?? null, after?.id ?? null, limit])) as NoticeRow[]).map(noticeOf);
  }

  async noticesSeen(ids: readonly string[], at: Date): Promise<number> {
    const [, count] = (await this.db.query("update notices set seen_at = $2 where id = any($1::uuid[]) and seen_at is null", [ids, at])) as [unknown, number];
    return count;
  }

  async digestSeenAt(): Promise<Date | null> {
    const [row] = (await this.db.query("select at from digest_seen")) as Array<{ at: Date }>;
    return row?.at ?? null;
  }

  async digestSeen(at: Date): Promise<void> {
    await this.db.query("insert into digest_seen (at) values ($1) on conflict (one) do update set at = greatest(digest_seen.at, excluded.at)", [at]);
  }

  async prune(now: Date): Promise<void> {
    await this.db.query("delete from notices where at < $1::timestamptz - make_interval(days => $2)", [now, NOTICE_DAYS]);
    await this.db.query("delete from inbox_marks where updated_at < $1::timestamptz - make_interval(days => $2)", [now, MARK_DAYS]);
  }
}

/** A `budget.held` event is written just after the ticket is queued; the two clocks are the database's and the machine's. */
const CLOCK_SLACK = "5 seconds";

/** What the rows of the tickets do not hold. Each is one query over the ids given. */
export class PgTicketFacts {
  constructor(private readonly db: DataSource) {}

  /** Changes when a ticket was made, changed or deleted, or a gate was opened, changed or closed: one cheap query in place of reading every ticket.
   *  A gate's own row may change with no write to its ticket (a hold), so the open ones are in it by their row versions. */
  async signature(): Promise<string> {
    const [row] = (await this.db.query(
      "select (select max(seq) from tasks) as seq, (select count(*) from tasks) as tasks, (select md5(string_agg(id::text || xmin::text, ',' order by id)) from approvals where decision is null) as gates",
    )) as Array<{ seq: string | null; tasks: string; gates: string | null }>;
    return `${row!.seq} ${row!.tasks} ${row!.gates}`;
  }

  /** Each ticket's last event: what it was last heard from. */
  async lastEvents(ids: readonly string[]): Promise<Map<string, Date>> {
    if (ids.length === 0) return new Map();
    return new Map(((await this.db.query("select task_id, max(at) as at from events where task_id = any($1::uuid[]) group by task_id", [ids])) as Array<{ task_id: string; at: Date }>).map((r) => [r.task_id, r.at]));
  }

  /** The budget that keeps a queued ticket in the queue: its last `budget.held` since it was queued. */
  async holds(ids: readonly string[]): Promise<Map<string, { why: string; at: Date }>> {
    if (ids.length === 0) return new Map();
    const rows = (await this.db.query(
      `select distinct on (e.task_id) e.task_id, e.payload->>'reason' as why, e.at from events e join tasks t on t.id = e.task_id
       where e.kind = 'budget.held' and t.queued and e.task_id = any($1::uuid[]) and e.at >= coalesce(t.queued_at, t.created_at) - interval '${CLOCK_SLACK}' order by e.task_id, e.id desc`,
      [ids],
    )) as Array<{ task_id: string; why: string | null; at: Date }>;
    return new Map(rows.map((r) => [r.task_id, { why: r.why ?? "a budget holds it", at: r.at }]));
  }

  /** The issues of these tickets that someone moved in Jira since then. */
  async jiraMoves(ids: readonly string[], since: Date): Promise<Array<{ taskId: string; eventId: string }>> {
    if (ids.length === 0) return [];
    return ((await this.db.query("select id, task_id from events where task_id = any($1::uuid[]) and kind = 'jira.moved' and at > $2 order by id", [ids, since])) as Array<{ id: string; task_id: string }>).map((r) => ({ taskId: r.task_id, eventId: String(r.id) }));
  }
}
