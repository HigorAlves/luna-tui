import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * The card a helper call was made for, so its cost and time can be read per task. Null for a call with no card and for every row from before.
 * Like a stage run's row, it goes with its task (ON DELETE CASCADE).
 */
export class AddPackRunTaskId1796300000000 implements MigrationInterface {
    name = 'AddPackRunTaskId1796300000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "pack_runs" ADD "task_id" uuid`);
        await queryRunner.query(`CREATE INDEX "IDX_pack_runs_task_id" ON "pack_runs" ("task_id") `);
        await queryRunner.query(`ALTER TABLE "pack_runs" ADD CONSTRAINT "FK_pack_runs_task_id" FOREIGN KEY ("task_id") REFERENCES "tasks"("id") ON DELETE CASCADE ON UPDATE NO ACTION`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "pack_runs" DROP CONSTRAINT "FK_pack_runs_task_id"`);
        await queryRunner.query(`DROP INDEX "IDX_pack_runs_task_id"`);
        await queryRunner.query(`ALTER TABLE "pack_runs" DROP COLUMN "task_id"`);
    }
}
