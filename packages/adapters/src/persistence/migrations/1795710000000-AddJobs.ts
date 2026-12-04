import { MigrationInterface, QueryRunner } from "typeorm";

/** The jobs: what was asked to run, how it stands and what it answered. The input is not kept. Additive. */
export class AddJobs1795710000000 implements MigrationInterface {
    name = 'AddJobs1795710000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "jobs" (
            "id" uuid NOT NULL,
            "kind" text NOT NULL,
            "state" text NOT NULL DEFAULT 'queued',
            "created_at" timestamptz NOT NULL,
            "started_at" timestamptz,
            "finished_at" timestamptz,
            "error" jsonb,
            "result" jsonb,
            CONSTRAINT "PK_jobs" PRIMARY KEY ("id")
        )`);
        await queryRunner.query(`CREATE INDEX "IDX_jobs_created_at" ON "jobs" ("created_at")`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "jobs"`);
    }

}
