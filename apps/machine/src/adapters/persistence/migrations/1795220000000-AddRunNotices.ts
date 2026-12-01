import { MigrationInterface, QueryRunner } from "typeorm";

/** A stage run that starts, learns its engine or ends says so on `luna_stream` when its transaction commits:
 *  the stream's `run.started` and `run.ended`, whoever wrote the row. They are live only and carry no path. */
export class AddRunNotices1795220000000 implements MigrationInterface {
    name = 'AddRunNotices1795220000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE FUNCTION "run_notice"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  said jsonb := jsonb_build_object('taskId', NEW."task_id", 'runId', NEW."id", 'stage', NEW."stage");
  iso text := 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"';
BEGIN
  IF NEW."status" = 'running' AND (TG_OP = 'INSERT' OR NEW."engine" IS DISTINCT FROM OLD."engine") THEN
    PERFORM pg_notify('luna_stream', (said || jsonb_build_object('type', 'run.started', 'attempt', NEW."attempt", 'engine', NEW."engine", 'startedAt', to_char(NEW."started_at" AT TIME ZONE 'UTC', iso)))::text);
  ELSIF TG_OP = 'UPDATE' AND OLD."status" = 'running' AND NEW."status" <> 'running' THEN
    PERFORM pg_notify('luna_stream', (said || jsonb_build_object('type', 'run.ended', 'status', NEW."status", 'outcome', NEW."outcome", 'endedAt', to_char(coalesce(NEW."ended_at", now()) AT TIME ZONE 'UTC', iso)))::text);
  END IF;
  RETURN NULL;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "stage_runs_notice" AFTER INSERT OR UPDATE ON "stage_runs" FOR EACH ROW EXECUTE FUNCTION "run_notice"()`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TRIGGER "stage_runs_notice" ON "stage_runs"`);
        await queryRunner.query(`DROP FUNCTION "run_notice"()`);
    }

}
