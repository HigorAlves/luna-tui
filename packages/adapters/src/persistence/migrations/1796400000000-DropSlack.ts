import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * The Slack inbox goes: its tables, and the rows other tables kept for it. `down` makes the seven tables again, empty, in their last shape.
 */
export class DropSlack1796400000000 implements MigrationInterface {
    name = 'DropSlack1796400000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        for (const table of ["slack_cleared_cards", "slack_learned", "slack_workspaces", "slack_drafts", "slack_triage_runs", "slack_watches", "slack_items"]) {
            await queryRunner.query(`DROP TABLE IF EXISTS "${table}"`);
        }
        await queryRunner.query(`DELETE FROM "settings" WHERE "area" = 'slack'`);
        await queryRunner.query(`DELETE FROM "inbox_marks" WHERE "key" LIKE 'slack:%'`);
        await queryRunner.query(`DELETE FROM "inbox_conditions" WHERE "id" LIKE 'slack|%'`);
        await queryRunner.query(`DELETE FROM "notices" WHERE "kind" = 'slack' OR "entity" = 'slack'`);
        await queryRunner.query(`DELETE FROM "inbox_baseline" WHERE "source" = 'slack'`);
        await queryRunner.query(`DELETE FROM "pack_runs" WHERE "pack" IN ('slack_triage', 'chat_triage', 'conversation_assess', 'conversation_relation', 'conversation_reply')`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "slack_items" ("id" text NOT NULL, "kind" text NOT NULL, "channel" jsonb NOT NULL, "author" jsonb NOT NULL, "text" text NOT NULL DEFAULT '', "thread_ts" text, "context" jsonb NOT NULL DEFAULT '[]'::jsonb, "permalink" text NOT NULL DEFAULT '', "ts" TIMESTAMP WITH TIME ZONE NOT NULL, "slack_ts" text NOT NULL, "matched" jsonb NOT NULL DEFAULT '[]'::jsonb, "count" integer NOT NULL DEFAULT '1', "replies" integer NOT NULL DEFAULT '0', "you_replied" boolean NOT NULL DEFAULT false, "seen_at" TIMESTAMP WITH TIME ZONE, "done_at" TIMESTAMP WITH TIME ZONE, "snoozed_until" TIMESTAMP WITH TIME ZONE, "reopened_at" TIMESTAMP WITH TIME ZONE, "replied_at" TIMESTAMP WITH TIME ZONE, "arrived_at" TIMESTAMP WITH TIME ZONE NOT NULL, "triage" jsonb, "linked" jsonb NOT NULL DEFAULT '{"pr":null,"taskId":null}'::jsonb, "created_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), "updated_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), "conversation" jsonb, "workspace" text NOT NULL DEFAULT '', "undo" jsonb, CONSTRAINT "PK_slack_items" PRIMARY KEY ("id"))`);
        await queryRunner.query(`CREATE INDEX "IDX_slack_items_done_at" ON "slack_items" ("done_at") `);
        await queryRunner.query(`CREATE INDEX "IDX_slack_items_arrived_at" ON "slack_items" ("arrived_at") `);
        await queryRunner.query(`CREATE INDEX "IDX_slack_items_workspace" ON "slack_items" ("workspace") `);
        await queryRunner.query(`CREATE TABLE "slack_watches" ("id" uuid NOT NULL DEFAULT gen_random_uuid(), "kind" text NOT NULL, "value" text NOT NULL, "label" text NOT NULL, "channels" jsonb NOT NULL DEFAULT '[]'::jsonb, "enabled" boolean NOT NULL DEFAULT true, "builtin" boolean NOT NULL DEFAULT false, "priority" text, "created_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), "workspace" text NOT NULL DEFAULT '', CONSTRAINT "PK_slack_watches" PRIMARY KEY ("id"))`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_slack_watches_workspace_kind_value" ON "slack_watches" ("workspace", "kind", "value") `);
        await queryRunner.query(`CREATE TABLE "slack_triage_runs" ("id" uuid NOT NULL DEFAULT gen_random_uuid(), "started_at" TIMESTAMP WITH TIME ZONE NOT NULL, "ended_at" TIMESTAMP WITH TIME ZONE NOT NULL, "items" integer NOT NULL DEFAULT '0', "model" text NOT NULL DEFAULT '', "turns" integer NOT NULL DEFAULT '0', "cost_usd" numeric(10,4), "ok" boolean NOT NULL DEFAULT false, "error" text, "engine" text, "runtime" text, "model_id" text, "sdk_version" text, "fingerprint" text, CONSTRAINT "PK_slack_triage_runs" PRIMARY KEY ("id"))`);
        await queryRunner.query(`CREATE INDEX "IDX_slack_triage_runs_started_at" ON "slack_triage_runs" ("started_at") `);
        await queryRunner.query(`CREATE TABLE "slack_drafts" (
            "id" uuid NOT NULL DEFAULT gen_random_uuid(),
            "thread" text NOT NULL,
            "channel" text NOT NULL,
            "thread_ts" text NOT NULL,
            "kind" text NOT NULL,
            "status" text NOT NULL DEFAULT 'waiting',
            "text" text NOT NULL,
            "original" text,
            "card_id" text,
            "private" boolean NOT NULL DEFAULT false,
            "created_at" timestamptz NOT NULL DEFAULT now(),
            "expires_at" timestamptz NOT NULL,
            "decided_at" timestamptz,
            "history" jsonb NOT NULL DEFAULT '[]',
            "records" jsonb NOT NULL DEFAULT '{}',
            "workspace" text NOT NULL DEFAULT '',
            CONSTRAINT "PK_slack_drafts" PRIMARY KEY ("id")
        )`);
        await queryRunner.query(`CREATE UNIQUE INDEX "UQ_slack_drafts_waiting" ON "slack_drafts" ("thread") WHERE "status" = 'waiting'`);
        await queryRunner.query(`CREATE TABLE "slack_workspaces" ("id" text NOT NULL, "name" text NOT NULL, "url" text, "user_id" text NOT NULL, "user_name" text NOT NULL, "credential" text NOT NULL, "started_ts" text NOT NULL, "since_ts" text, "read_to_ts" text, "channels" jsonb NOT NULL DEFAULT '{}'::jsonb, "polled_at" timestamptz, "digest_day" text, "removed_at" timestamptz, "created_at" timestamptz NOT NULL DEFAULT now(), CONSTRAINT "PK_slack_workspaces" PRIMARY KEY ("id"))`);
        await queryRunner.query(`CREATE TABLE "slack_learned" ("workspace" text NOT NULL, "key" text NOT NULL, "label" text, "direction" text NOT NULL, "n" integer NOT NULL DEFAULT 1, CONSTRAINT "PK_slack_learned" PRIMARY KEY ("workspace", "key"))`);
        await queryRunner.query(`CREATE TABLE "slack_cleared_cards" ("task_id" uuid NOT NULL, "at" timestamptz NOT NULL, CONSTRAINT "PK_slack_cleared_cards" PRIMARY KEY ("task_id"), CONSTRAINT "FK_slack_cleared_cards_task" FOREIGN KEY ("task_id") REFERENCES "tasks"("id") ON DELETE CASCADE)`);
    }

}
