import { MigrationInterface, QueryRunner } from "typeorm";

/** A Jira ticket is one per site and key: `PLAT-123` can exist on two sites. A row from before takes the site its permalink is on; a GitHub one has none (''). */
export class AddTicketSite1795500000000 implements MigrationInterface {
    name = 'AddTicketSite1795500000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tickets" ADD "site" text NOT NULL DEFAULT ''`);
        await queryRunner.query(`UPDATE "tickets" SET "site" = coalesce(substring(lower("canonical"->>'permalink') from '^https://([a-z0-9-]+([.][a-z0-9-]+)+(:[0-9]+)?)'), '') WHERE "canonical"->>'tool' = 'jira'`);
        await queryRunner.query(`ALTER TABLE "tickets" DROP CONSTRAINT "PK_tickets"`);
        await queryRunner.query(`ALTER TABLE "tickets" ADD CONSTRAINT "PK_tickets" PRIMARY KEY ("key", "site")`);
    }

    /** One row per key again: of a key on two sites, the one that changed last stays. */
    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DELETE FROM "tickets" t USING "tickets" newer WHERE newer."key" = t."key" AND (newer."updated_at", newer."site") > (t."updated_at", t."site")`);
        await queryRunner.query(`ALTER TABLE "tickets" DROP CONSTRAINT "PK_tickets"`);
        await queryRunner.query(`ALTER TABLE "tickets" DROP COLUMN "site"`);
        await queryRunner.query(`ALTER TABLE "tickets" ADD CONSTRAINT "PK_tickets" PRIMARY KEY ("key")`);
    }

}
