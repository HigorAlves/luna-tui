import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * The planner's entities and a ticket's comments and subtasks, one row each with its fields in `value` (their wire names), so `field_seq` can say when
 * each last changed. `seq` comes from `task_seq` under the advisory lock of the `tasks_seq` trigger: one cursor covers tickets and entities.
 * A deleted entity keeps its row with an empty value (its id is never given again) until the prune. `project_counters` holds the last number a
 * project gave; it is beside the project so that a new ticket does not change the project.
 */
export class AddPlannerItems1795320000000 implements MigrationInterface {
    name = 'AddPlannerItems1795320000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "planner_items" (
            "entity" text NOT NULL, "id" text NOT NULL, "value" jsonb NOT NULL, "task_id" uuid REFERENCES "tasks"("id") ON DELETE CASCADE,
            "seq" bigint NOT NULL, "field_seq" jsonb NOT NULL DEFAULT '{}'::jsonb, "created_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), "deleted_at" TIMESTAMP WITH TIME ZONE,
            PRIMARY KEY ("entity", "id"))`);
        await queryRunner.query(`CREATE INDEX "IDX_planner_items_task" ON "planner_items" ("task_id")`);
        await queryRunner.query(`CREATE INDEX "IDX_planner_items_seq" ON "planner_items" ("seq")`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_planner_items_prefix" ON "planner_items" ((value->>'prefix')) WHERE "entity" = 'project' AND "deleted_at" IS NULL AND "value"->>'archived' = 'false'`);
        await queryRunner.query(`CREATE TABLE "project_counters" ("project_id" uuid PRIMARY KEY, "last" integer NOT NULL DEFAULT 0)`);
        await queryRunner.query(`CREATE FUNCTION "planner_item_stamp"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE k text;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW."value" = OLD."value" AND NEW."deleted_at" IS NOT DISTINCT FROM OLD."deleted_at" THEN
    NEW."seq" := OLD."seq";
    NEW."field_seq" := OLD."field_seq";
    RETURN NEW;
  END IF;
  PERFORM pg_advisory_xact_lock(7419400001);
  NEW."seq" := nextval('task_seq');
  IF TG_OP = 'UPDATE' THEN
    FOR k IN SELECT key FROM jsonb_each(NEW."value") WHERE value IS DISTINCT FROM OLD."value"->key LOOP
      NEW."field_seq" := NEW."field_seq" || jsonb_build_object(k, NEW."seq");
    END LOOP;
  END IF;
  RETURN NEW;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "planner_items_stamp" BEFORE INSERT OR UPDATE ON "planner_items" FOR EACH ROW EXECUTE FUNCTION "planner_item_stamp"()`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "planner_items"`);
        await queryRunner.query(`DROP FUNCTION "planner_item_stamp"()`);
        await queryRunner.query(`DROP TABLE "project_counters"`);
    }
}
