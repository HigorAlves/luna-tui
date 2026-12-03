// The tables' part of `SlackRetention`. Plain SQL: an ORM write would move a card's `updated_at`, which orders the inbox and the digest.
import type { DataSource } from "typeorm";

import type { RetainedItem, SlackRetentionStore } from "@hardness/application/slack";

type Records = { id: string; assessed: Record<string, string> | null; relation: string | null };
const itemOf = (r: Records): RetainedItem => ({ id: r.id, records: [...new Set([...Object.values(r.assessed ?? {}), ...(r.relation ? [r.relation] : [])])] });

/** Done before the cutoff ($1), or of a workspace removed before it. */
const DUE = `(i.done_at < $1 or exists (select 1 from slack_workspaces w where w.id = i.workspace and w.removed_at < $1))`;
/** `namesSlack` (packages/domain/src/slack/slack-text.ts) in SQL. */
const SLACK_CARD = `(t.source->>'kind' = 'slack' or t.card->'sources' @> '[{"kind":"slack"}]'::jsonb or t.card->'audience' @> '[{"kind":"slack"}]'::jsonb
  or (t.source->>'kind' = 'luna' and exists (select 1 from jsonb_object_keys(case when jsonb_typeof(t.card->'links') = 'object' then t.card->'links' else '{}'::jsonb end) k where k like 'slack:%')))`;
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

  async endedCards(cutoff: Date, limit: number): Promise<Array<{ taskId: string; runIds: string[]; records: string[] }>> {
    const rows: Array<{ id: string; runs: string[]; dedup: string | null }> = await this.db.query(
      `select t.id, t.card->'dedup'->>'recordId' as dedup, array(select r.id::text from stage_runs r where r.task_id = t.id order by r.started_at, r.id) as runs
       from tasks t
       where t.state in ('closed', 'archived') and coalesce(t.state_since, t.updated_at) < $1 and ${SLACK_CARD}
         and not exists (select 1 from slack_cleared_cards c where c.task_id = t.id)
         and not exists (select 1 from slack_items i where i.linked->>'taskId' = t.id::text and ${DUE} is not true)
       order by t.state_since nulls first, t.id limit $2`,
      [cutoff, limit],
    );
    return rows.map((r) => ({ taskId: r.id, runIds: r.runs, records: r.dedup ? [r.dedup] : [] }));
  }

  async clearCard(taskId: string, clear: <T>(value: T) => T): Promise<void> {
    await this.db.transaction(async (m) => {
      // The card's row is locked as a step of the pipeline locks it, so none starts in between.
      const [task] = await m.query(`select state from tasks where id = $1 for update`, [taskId]);
      if (!task || !["closed", "archived"].includes(task.state)) throw new Error("the card has not ended any more");
      for (const { id, requested } of await m.query(`select id, requested from approvals where task_id = $1`, [taskId])) await m.query(`update approvals set requested = $2 where id = $1`, [id, JSON.stringify(clear(requested))]);
      for (const { id, payload } of await m.query(`select id, payload from events where task_id = $1`, [taskId])) await m.query(`update events set payload = $2 where id = $1`, [id, JSON.stringify(clear(payload))]);
      await m.query(`update stage_runs set transcript_path = null where task_id = $1 and transcript_path is not null`, [taskId]);
    });
  }

  async markCard(taskId: string, at: Date): Promise<void> {
    await this.db.query(`insert into slack_cleared_cards (task_id, at) values ($1,$2) on conflict do nothing`, [taskId, at]);
  }

  async pruneRuns(before: Date): Promise<number> {
    const [, count] = (await this.db.query(`delete from slack_triage_runs where started_at < $1`, [before])) as [unknown[], number];
    return count;
  }
}
