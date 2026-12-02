import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * What a stage run keeps of how it went, for the task page: the effort it ran at, the tokens its runtime counted and the error text it ended with.
 * Only recorded: nothing the pipeline decides reads them. Effort and tokens are null on runs from before; the error of a finished run is read back
 * from its `stage.finished` event, where it was (the event window of the task detail no longer needs to reach it).
 */
export class AddRunEffortTokensError1796200000000 implements MigrationInterface {
    name = 'AddRunEffortTokensError1796200000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "stage_runs" ADD "effort" text, ADD "tokens" jsonb, ADD "error" text`);
        await queryRunner.query(`UPDATE "stage_runs" SET "error" = e."error" FROM (SELECT DISTINCT ON (stage_run_id) stage_run_id, payload->>'error' AS "error" FROM "events" WHERE kind = 'stage.finished' AND stage_run_id IS NOT NULL AND payload->>'error' IS NOT NULL ORDER BY stage_run_id, id DESC) e WHERE "stage_runs"."id" = e.stage_run_id`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "stage_runs" DROP COLUMN "error", DROP COLUMN "tokens", DROP COLUMN "effort"`);
    }
}
