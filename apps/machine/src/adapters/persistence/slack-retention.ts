// The tables' part of `SlackRetention`. Plain SQL: an ORM write would move a card's `updated_at`, which orders the inbox and the digest.
import type { DataSource } from "typeorm";

import type { RetainedItem, SlackRetentionStore } from "../../application/slack-retention.ts";

type Records = { id: string; assessed: Record<string, string> | null; relation: string | null };
const itemOf = (r: Records): RetainedItem => ({ id: r.id, records: [...new Set([...Object.values(r.assessed ?? {}), ...(r.relation ? [r.relation] : [])])] });

/** Done before the cutoff ($1), or of a workspace removed before it. */
const DUE = `(i.done_at < $1 or exists (select 1 from slack_workspaces w where w.id = i.workspace and w.removed_at < $1))`;
const RECORDS = `i.id, i.conversation->'classification'->'records' as assessed, i.conversation->'relation'->>'record' as relation`;

export class PgSlackRetention implements SlackRetentionStore {
  constructor(private readonly db: DataSource) {}

  async due(cutoff: Date): Promise<RetainedItem[]> {
    return (await this.db.query(`select ${RECORDS} from slack_items i where ${DUE} order by i.id`, [cutoff])).map(itemOf);
  }

  async kept(cutoff: Date): Promise<RetainedItem[]> {
    return (await this.db.query(`select ${RECORDS} from slack_items i where ${DUE} is not true`, [cutoff])).map(itemOf);
  }

  async clearDrafts(ids: string[], cutoff: Date): Promise<number> {
    const [, count] = (await this.db.query(
      `update slack_drafts d set text = '', original = null, status = case when d.status = 'waiting' then 'expired' else d.status end,
         history = (select coalesce(jsonb_agg(h - 'from'), '[]'::jsonb) from jsonb_array_elements(d.history) h)
       where (d.text <> '' or d.original is not null) and (d.thread = any($1) or (d.created_at < $2 and not exists (select 1 from slack_items i where i.id = d.thread)))`,
      [ids, cutoff],
    )) as [unknown[], number];
    return count;
  }

  async clearCards(ids: string[], cutoff: Date): Promise<number> {
    const [, count] = (await this.db.query(
      `update tasks t set card = t.card - 'history'
       where t.card ? 'history' and (t.source->>'kind' in ('slack', 'luna') or t.card->'sources' @> '[{"kind":"slack"}]'::jsonb)
         and (exists (select 1 from slack_items i where i.id = any($1) and i.linked->>'taskId' = t.id::text)
           or (t.source->>'kind' = 'slack' and t.state in ('closed', 'archived') and t.updated_at < $2 and not exists (select 1 from slack_items i where i.linked->>'taskId' = t.id::text)))`,
      [ids, cutoff],
    )) as [unknown[], number];
    return count;
  }

  async deleteItems(ids: string[], cutoff: Date): Promise<number> {
    const [, count] = (await this.db.query(`delete from slack_items i where i.id = any($2) and ${DUE}`, [cutoff, ids])) as [unknown[], number];
    return count;
  }

  async pruneRuns(before: Date): Promise<number> {
    const [, count] = (await this.db.query(`delete from slack_triage_runs where started_at < $1`, [before])) as [unknown[], number];
    return count;
  }
}
