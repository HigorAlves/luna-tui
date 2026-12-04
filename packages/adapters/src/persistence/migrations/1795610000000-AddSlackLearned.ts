import { MigrationInterface, QueryRunner } from "typeorm";

/** What the inbox learned from you, per workspace: it was the machine-written slack-triage.learned.md. */
export class AddSlackLearned1795610000000 implements MigrationInterface {
    name = 'AddSlackLearned1795610000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "slack_learned" ("workspace" text NOT NULL, "key" text NOT NULL, "label" text, "direction" text NOT NULL, "n" integer NOT NULL DEFAULT 1, CONSTRAINT "PK_slack_learned" PRIMARY KEY ("workspace", "key"))`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "slack_learned"`);
    }

}
