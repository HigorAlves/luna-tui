import { MigrationInterface, QueryRunner } from "typeorm";

/** What an item was before your last done or snooze, for `POST /slack/items/{id}/undo`. */
export class AddSlackItemUndo1795620000000 implements MigrationInterface {
    name = 'AddSlackItemUndo1795620000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "slack_items" ADD "undo" jsonb`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "slack_items" DROP COLUMN "undo"`);
    }

}
