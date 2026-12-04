import { MigrationInterface, QueryRunner } from "typeorm";

/** The cards that came from Slack and were cleared of its text 30 days after they ended, so each is cleared once. */
export class AddSlackClearedCards1795630000000 implements MigrationInterface {
    name = 'AddSlackClearedCards1795630000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "slack_cleared_cards" ("task_id" uuid NOT NULL, "at" timestamptz NOT NULL, CONSTRAINT "PK_slack_cleared_cards" PRIMARY KEY ("task_id"), CONSTRAINT "FK_slack_cleared_cards_task" FOREIGN KEY ("task_id") REFERENCES "tasks"("id") ON DELETE CASCADE)`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "slack_cleared_cards"`);
    }

}
