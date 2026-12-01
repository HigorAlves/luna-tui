import { MigrationInterface, QueryRunner } from "typeorm";

/** Several Slack workspaces (RFC 0014): what the machine keeps of each, and the workspace on an item, a watch and a draft. `''` is a row from before; the workspace that was configured takes those, with its team id in their ids, once it answers who it is. */
export class AddSlackWorkspaces1795600000000 implements MigrationInterface {
    name = 'AddSlackWorkspaces1795600000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "slack_workspaces" ("id" text NOT NULL, "name" text NOT NULL, "url" text, "user_id" text NOT NULL, "user_name" text NOT NULL, "credential" text NOT NULL, "started_ts" text NOT NULL, "since_ts" text, "read_to_ts" text, "channels" jsonb NOT NULL DEFAULT '{}'::jsonb, "polled_at" timestamptz, "digest_day" text, "removed_at" timestamptz, "created_at" timestamptz NOT NULL DEFAULT now(), CONSTRAINT "PK_slack_workspaces" PRIMARY KEY ("id"))`);
        await queryRunner.query(`ALTER TABLE "slack_items" ADD "workspace" text NOT NULL DEFAULT ''`);
        await queryRunner.query(`CREATE INDEX "IDX_slack_items_workspace" ON "slack_items" ("workspace") `);
        await queryRunner.query(`ALTER TABLE "slack_drafts" ADD "workspace" text NOT NULL DEFAULT ''`);
        await queryRunner.query(`ALTER TABLE "slack_watches" ADD "workspace" text NOT NULL DEFAULT ''`);
        await queryRunner.query(`DROP INDEX "IDX_slack_watches_kind_value"`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_slack_watches_workspace_kind_value" ON "slack_watches" ("workspace", "kind", "value") `);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP INDEX "IDX_slack_watches_workspace_kind_value"`);
        // The same watch on two workspaces was one before: the oldest stays.
        await queryRunner.query(`DELETE FROM "slack_watches" w USING "slack_watches" o WHERE w."kind" = o."kind" AND w."value" = o."value" AND (o."created_at", o."id") < (w."created_at", w."id")`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_slack_watches_kind_value" ON "slack_watches" ("kind", "value") `);
        await queryRunner.query(`ALTER TABLE "slack_watches" DROP COLUMN "workspace"`);
        await queryRunner.query(`UPDATE "slack_drafts" SET "status" = 'superseded' WHERE "workspace" <> '' AND "status" = 'waiting' AND EXISTS (SELECT 1 FROM "slack_drafts" o WHERE o."id" < "slack_drafts"."id" AND o."status" = 'waiting' AND right(o."thread", -length(o."workspace") - 1) = right("slack_drafts"."thread", -length("slack_drafts"."workspace") - 1))`);
        await queryRunner.query(`UPDATE "slack_drafts" SET "thread" = right("thread", -length("workspace") - 1) WHERE "workspace" <> ''`);
        await queryRunner.query(`ALTER TABLE "slack_drafts" DROP COLUMN "workspace"`);
        // The old id has no team: where two workspaces hold the same channel and message, the newer read stays.
        await queryRunner.query(`DELETE FROM "slack_items" i USING "slack_items" o WHERE i."id" <> o."id" AND right(i."id", -length(i."workspace") - CASE WHEN i."workspace" = '' THEN 0 ELSE 1 END) = right(o."id", -length(o."workspace") - CASE WHEN o."workspace" = '' THEN 0 ELSE 1 END) AND (o."arrived_at", o."id") > (i."arrived_at", i."id")`);
        await queryRunner.query(`UPDATE "slack_items" SET "id" = right("id", -length("workspace") - 1) WHERE "workspace" <> ''`);
        await queryRunner.query(`DROP INDEX "IDX_slack_items_workspace"`);
        await queryRunner.query(`ALTER TABLE "slack_items" DROP COLUMN "workspace"`);
        await queryRunner.query(`DROP TABLE "slack_workspaces"`);
    }

}
