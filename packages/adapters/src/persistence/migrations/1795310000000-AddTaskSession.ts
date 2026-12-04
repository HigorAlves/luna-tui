import { MigrationInterface, QueryRunner } from "typeorm";

/** A session on someone's Mac that works a ticket (`tasks.execution`, `tasks.session`), what a hand-off leaves for the pipeline's first stage
 *  (`tasks.handoff`), and the report keys a session has sent, so one that is sent again changes nothing. */
export class AddTaskSession1795310000000 implements MigrationInterface {
    name = 'AddTaskSession1795310000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tasks" ADD "execution" text NOT NULL DEFAULT 'pipeline', ADD "session" jsonb, ADD "handoff" jsonb`);
        await queryRunner.query(`CREATE TABLE "session_reports" ("task_id" uuid NOT NULL REFERENCES "tasks"("id") ON DELETE CASCADE, "session_id" uuid NOT NULL, "report_key" text NOT NULL, "at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), PRIMARY KEY ("task_id", "session_id", "report_key"))`);
        await queryRunner.query(`CREATE FUNCTION "task_session_seq"() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."session" IS DISTINCT FROM OLD."session" THEN
    NEW."field_seq" := NEW."field_seq" || jsonb_build_object('session', NEW."seq");
  END IF;
  RETURN NEW;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "tasks_zz_session_seq" BEFORE UPDATE ON "tasks" FOR EACH ROW EXECUTE FUNCTION "task_session_seq"()`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TRIGGER "tasks_zz_session_seq" ON "tasks"`);
        await queryRunner.query(`DROP FUNCTION "task_session_seq"()`);
        await queryRunner.query(`DROP TABLE "session_reports"`);
        await queryRunner.query(`ALTER TABLE "tasks" DROP COLUMN "handoff", DROP COLUMN "session", DROP COLUMN "execution"`);
    }
}
