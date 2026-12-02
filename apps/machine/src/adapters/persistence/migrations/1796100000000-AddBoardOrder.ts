import { MigrationInterface, QueryRunner } from "typeorm";

/** Luna's manual order of a board column's cards is a planner entity (`board_order`), one live row per project (or none) and column. The machine never reads it. */
export class AddBoardOrder1796100000000 implements MigrationInterface {
    name = 'AddBoardOrder1796100000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_planner_items_board_order" ON "planner_items" (coalesce("value"->>'projectId', ''), ("value"->>'column')) WHERE "entity" = 'board_order' AND "deleted_at" IS NULL`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP INDEX "IDX_planner_items_board_order"`);
    }
}
