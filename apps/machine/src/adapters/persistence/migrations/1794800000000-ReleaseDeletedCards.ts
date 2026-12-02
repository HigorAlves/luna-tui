import type { MigrationInterface, QueryRunner } from "typeorm";

export class ReleaseDeletedCards1794800000000 implements MigrationInterface {
    name = 'ReleaseDeletedCards1794800000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        // A card deleted before the delete released its ticket left the ticket pointing at nothing: no card could be made from it again.
        await queryRunner.query(`UPDATE "tickets" SET "card_id" = NULL, "card_claimed_at" = NULL, "machine_status" = NULL, "updated_at" = now() WHERE "card_id" IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "tasks" WHERE "tasks"."id"::text = "tickets"."card_id")`);
    }

    public async down(): Promise<void> {
        // The links were to cards that are gone: there is nothing to put back.
    }
}
