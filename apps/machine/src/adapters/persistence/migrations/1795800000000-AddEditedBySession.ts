import { MigrationInterface, QueryRunner } from "typeorm";

/** What a session wrote of a ticket that no person has edited or approved since, and when it last did (RFC 0015, Sessions); null is nothing. */
export class AddEditedBySession1795800000000 implements MigrationInterface {
    name = 'AddEditedBySession1795800000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tasks" ADD "edited_by_session" jsonb`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tasks" DROP COLUMN "edited_by_session"`);
    }
}
