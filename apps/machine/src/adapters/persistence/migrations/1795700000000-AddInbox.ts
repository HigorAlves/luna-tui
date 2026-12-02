import { MigrationInterface, QueryRunner } from "typeorm";

/** The inbox: a person's marks, the conditions that are open, the notices made, and when the digest was last seen. Ids and times only. Additive. */
export class AddInbox1795700000000 implements MigrationInterface {
    name = 'AddInbox1795700000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "inbox_marks" (
            "key" text NOT NULL,
            "episode" text NOT NULL,
            "snoozed_until" timestamptz,
            "done_at" timestamptz,
            "seen_at" timestamptz,
            "rev" integer NOT NULL DEFAULT 1,
            "updated_at" timestamptz NOT NULL DEFAULT now(),
            CONSTRAINT "PK_inbox_marks" PRIMARY KEY ("key")
        )`);
        await queryRunner.query(`CREATE TABLE "inbox_conditions" (
            "id" text NOT NULL,
            "entered_at" timestamptz NOT NULL,
            CONSTRAINT "PK_inbox_conditions" PRIMARY KEY ("id")
        )`);
        await queryRunner.query(`CREATE TABLE "notices" (
            "id" uuid NOT NULL DEFAULT gen_random_uuid(),
            "kind" text NOT NULL,
            "entity" text NOT NULL,
            "ref_id" text NOT NULL,
            "episode" text NOT NULL,
            "at" timestamptz NOT NULL,
            "seen_at" timestamptz,
            CONSTRAINT "PK_notices" PRIMARY KEY ("id"),
            CONSTRAINT "UQ_notices_episode" UNIQUE ("kind", "entity", "ref_id", "episode")
        )`);
        await queryRunner.query(`CREATE INDEX "IDX_notices_at" ON "notices" ("at", "id")`);
        await queryRunner.query(`CREATE TABLE "inbox_baseline" (
            "source" text NOT NULL,
            "at" timestamptz NOT NULL,
            CONSTRAINT "PK_inbox_baseline" PRIMARY KEY ("source")
        )`);
        await queryRunner.query(`CREATE TABLE "digest_seen" (
            "one" boolean NOT NULL DEFAULT true,
            "at" timestamptz NOT NULL,
            CONSTRAINT "PK_digest_seen" PRIMARY KEY ("one"),
            CONSTRAINT "CK_digest_seen_one" CHECK ("one")
        )`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        for (const table of ["digest_seen", "inbox_baseline", "notices", "inbox_conditions", "inbox_marks"]) await queryRunner.query(`DROP TABLE "${table}"`);
    }

}
