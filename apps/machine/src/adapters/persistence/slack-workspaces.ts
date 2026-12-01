// The `slack_workspaces` and `slack_learned` tables behind `SlackWorkspaceStore`.
import type { DataSource, EntityManager } from "typeorm";

import type { SlackCursors, SlackIdentity, SlackWorkspaceState, SlackWorkspaceStore } from "../../application/slack-workspaces.ts";
import type { LearnedPrior } from "../../domain/slack-rules.ts";

type Raw = Record<string, unknown>;
const stateOf = (r: Raw): SlackWorkspaceState => ({
  id: r.id as string, name: r.name as string, url: (r.url as string | null) ?? null, userId: r.user_id as string, userName: r.user_name as string, credential: r.credential as string,
  startedTs: r.started_ts as string, sinceTs: (r.since_ts as string | null) ?? null, readToTs: (r.read_to_ts as string | null) ?? null, channels: (r.channels as Record<string, string>) ?? {},
  polledAt: (r.polled_at as Date | null) ?? null, removedAt: (r.removed_at as Date | null) ?? null,
});

/** The host of an address, lower-cased; null for none. */
function hostOf(url: string | null): string | null {
  try {
    return url ? new URL(url).host.toLowerCase() : null;
  } catch {
    return null;
  }
}

/** The host of the row's permalink, "" for a row with none. */
const PERMALINK_HOST = `lower(split_part(split_part(permalink, '://', 2), '/', 1))`;

export class PgSlackWorkspaces implements SlackWorkspaceStore {
  constructor(private readonly db: DataSource) {}

  async all(): Promise<SlackWorkspaceState[]> {
    return (await this.db.query(`select * from slack_workspaces order by created_at, id`)).map(stateOf);
  }

  async get(id: string): Promise<SlackWorkspaceState | null> {
    const [r] = await this.db.query(`select * from slack_workspaces where id = $1`, [id]);
    return r ? stateOf(r) : null;
  }

  async known(identity: SlackIdentity, credential: string, startedTs: string): Promise<SlackWorkspaceState> {
    const [r] = await this.db.query(
      `insert into slack_workspaces (id, name, url, user_id, user_name, credential, started_ts) values ($1,$2,$3,$4,$5,$6,$7)
       on conflict (id) do update set name = excluded.name, url = coalesce(excluded.url, slack_workspaces.url), user_id = excluded.user_id, user_name = excluded.user_name, credential = excluded.credential, removed_at = null
       returning *`,
      [identity.teamId, identity.teamName, identity.url, identity.userId, identity.userName, credential, startedTs],
    );
    return stateOf(r);
  }

  async saveCursors(id: string, c: SlackCursors): Promise<void> {
    await this.db.query(`update slack_workspaces set since_ts = $2, read_to_ts = $3, channels = $4, polled_at = $5 where id = $1`, [id, c.sinceTs, c.readToTs, JSON.stringify(c.channels), c.polledAt]);
  }

  async remove(id: string, at: Date): Promise<void> {
    await this.db.query(`update slack_workspaces set removed_at = coalesce(removed_at, $2) where id = $1`, [id, at]);
  }

  async claimDigest(id: string, day: string): Promise<boolean> {
    const [rows] = (await this.db.query(`update slack_workspaces set digest_day = $2 where id = $1 and digest_day is distinct from $2 returning id`, [id, day])) as [unknown[], number];
    return rows.length === 1;
  }

  async adopt(identity: SlackIdentity, { everything }: { everything: boolean }): Promise<number> {
    const team = identity.teamId;
    const host = hostOf(identity.url);
    if (!everything && host === null) return 0;
    const mine = everything ? `(${PERMALINK_HOST} = '' or $2::text is null or ${PERMALINK_HOST} = $2)` : `${PERMALINK_HOST} = $2`;
    return this.db.transaction(async (m: EntityManager) => {
      // A thread this workspace already holds under its new id keeps that row.
      await m.query(`delete from slack_items where workspace = '' and ${mine} and exists (select 1 from slack_items n where n.id = $1::text || ':' || slack_items.id)`, [team, host]);
      const [moved] = (await m.query(`update slack_items set id = $1::text || ':' || id, workspace = $1::text where workspace = '' and ${mine} returning id`, [team, host])) as [Array<{ id: string }>, number];
      const old = moved.map((r) => r.id.slice(team.length + 1));
      // A draft follows its thread; one whose thread is gone goes with the workspace that was configured.
      const drafts = `workspace = '' and (thread = any($2::text[])${everything ? ` or not exists (select 1 from slack_items i where i.id = slack_drafts.thread)` : ""})`;
      await m.query(`update slack_drafts set status = 'superseded' where status = 'waiting' and ${drafts} and exists (select 1 from slack_drafts n where n.thread = $1::text || ':' || slack_drafts.thread and n.status = 'waiting')`, [team, old]);
      await m.query(`update slack_drafts set thread = $1::text || ':' || thread, workspace = $1::text where ${drafts}`, [team, old]);
      if (everything || moved.length > 0) {
        await m.query(`update slack_watches set workspace = $1::text where workspace = '' and not exists (select 1 from slack_watches n where n.workspace = $1::text and n.kind = slack_watches.kind and n.value = slack_watches.value)`, [team]);
        await m.query(`delete from slack_watches where workspace = ''`);
      }
      return moved.length;
    });
  }

  async learned(workspace: string): Promise<Record<string, LearnedPrior>> {
    const rows: Raw[] = await this.db.query(`select * from slack_learned where workspace = $1 order by key`, [workspace]);
    return Object.fromEntries(rows.map((r) => [r.key as string, { direction: r.direction as LearnedPrior["direction"], n: Number(r.n), ...(r.label ? { label: r.label as string } : {}) }]));
  }

  async learn(workspace: string, key: string, direction: LearnedPrior["direction"], label?: string): Promise<void> {
    await this.db.query(
      `insert into slack_learned (workspace, key, label, direction, n) values ($1,$2,$3,$4,1)
       on conflict (workspace, key) do update set n = case when slack_learned.direction = excluded.direction then slack_learned.n + 1 else 1 end, direction = excluded.direction, label = coalesce(excluded.label, slack_learned.label)`,
      [workspace, key, label ?? null, direction],
    );
  }

  async importLearned(workspace: string, priors: Record<string, LearnedPrior>): Promise<void> {
    for (const [key, p] of Object.entries(priors)) await this.db.query(`insert into slack_learned (workspace, key, label, direction, n) values ($1,$2,$3,$4,$5) on conflict do nothing`, [workspace, key, p.label ?? null, p.direction, p.n]);
  }

  async unlearn(workspace: string, key: string, direction: LearnedPrior["direction"]): Promise<void> {
    await this.db.query(`update slack_learned set n = n - 1 where workspace = $1 and key = $2 and direction = $3`, [workspace, key, direction]);
    await this.db.query(`delete from slack_learned where workspace = $1 and key = $2 and n <= 0`, [workspace, key]);
  }
}
