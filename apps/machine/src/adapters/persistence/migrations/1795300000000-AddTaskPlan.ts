import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * The planner's fields of a ticket, 1:1 with its `tasks` row (RFC 0014). They are beside it, not in it, because any ORM write to `tasks` moves
 * `updated_at`, which the stale look, the inbox order, the digest and the prune read. A change here touches the row in SQL instead: `seq` is
 * stamped again (`plan_rev` moves, so a trigger that keeps the `seq` of an unchanged row stamps it too) and `updated_at` stays.
 * `field_seq` keeps, per editable field, the `seq` at which it last changed, for `If-Match` per field. Triggers fill all of it, so no writer is missed.
 */
export class AddTaskPlan1795300000000 implements MigrationInterface {
    name = 'AddTaskPlan1795300000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tasks" ADD "number" integer, ADD "repo" text, ADD "plan_rev" integer NOT NULL DEFAULT 0, ADD "plan_changed" text[] NOT NULL DEFAULT '{}', ADD "gate_rev" integer NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS "field_seq" jsonb NOT NULL DEFAULT '{}'::jsonb`);
        await queryRunner.query(`CREATE TABLE "task_plan" (
            "task_id" uuid PRIMARY KEY REFERENCES "tasks"("id") ON DELETE CASCADE,
            "project_id" uuid, "labels" jsonb NOT NULL DEFAULT '[]'::jsonb, "due_at" TIMESTAMP WITH TIME ZONE, "manual_priority" text NOT NULL DEFAULT 'none',
            "estimate_minutes" integer, "day" text, "day_order" double precision, "start_minute" integer, "sort_order" double precision,
            "recurrence_id" uuid, "event_ref" text, "recipe_id" uuid,
            "actual_seconds" integer NOT NULL DEFAULT 0, "rolled_count" integer NOT NULL DEFAULT 0, "last_roll" jsonb)`);
        await queryRunner.query(`CREATE INDEX "IDX_task_plan_project" ON "task_plan" ("project_id")`);
        await queryRunner.query(`CREATE INDEX "IDX_task_plan_day" ON "task_plan" ("day")`);
        await queryRunner.query(`INSERT INTO "task_plan" ("task_id") SELECT "id" FROM "tasks"`);

        await queryRunner.query(`CREATE FUNCTION "task_plan_make"() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO "task_plan" ("task_id") VALUES (NEW."id") ON CONFLICT DO NOTHING;
  RETURN NULL;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "tasks_plan_make" AFTER INSERT ON "tasks" FOR EACH ROW EXECUTE FUNCTION "task_plan_make"()`);

        await queryRunner.query(`CREATE FUNCTION "task_plan_touch"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE keys text[] := '{}';
BEGIN
  IF NEW."project_id" IS DISTINCT FROM OLD."project_id" THEN keys := array_append(keys, 'projectId'); END IF;
  IF NEW."labels" IS DISTINCT FROM OLD."labels" THEN keys := array_append(keys, 'labels'); END IF;
  IF NEW."due_at" IS DISTINCT FROM OLD."due_at" THEN keys := array_append(keys, 'dueAt'); END IF;
  IF NEW."manual_priority" IS DISTINCT FROM OLD."manual_priority" THEN keys := array_append(keys, 'manualPriority'); END IF;
  IF NEW."estimate_minutes" IS DISTINCT FROM OLD."estimate_minutes" THEN keys := array_append(keys, 'estimateMinutes'); END IF;
  IF NEW."day" IS DISTINCT FROM OLD."day" THEN keys := array_append(keys, 'day'); END IF;
  IF NEW."day_order" IS DISTINCT FROM OLD."day_order" THEN keys := array_append(keys, 'dayOrder'); END IF;
  IF NEW."start_minute" IS DISTINCT FROM OLD."start_minute" THEN keys := array_append(keys, 'startMinute'); END IF;
  IF NEW."sort_order" IS DISTINCT FROM OLD."sort_order" THEN keys := array_append(keys, 'order'); END IF;
  IF NEW."recurrence_id" IS DISTINCT FROM OLD."recurrence_id" THEN keys := array_append(keys, 'recurrenceId'); END IF;
  IF NEW."event_ref" IS DISTINCT FROM OLD."event_ref" THEN keys := array_append(keys, 'eventRef'); END IF;
  IF NEW."recipe_id" IS DISTINCT FROM OLD."recipe_id" THEN keys := array_append(keys, 'recipeId'); END IF;
  IF NEW."actual_seconds" IS DISTINCT FROM OLD."actual_seconds" THEN keys := array_append(keys, 'actualSeconds'); END IF;
  IF NEW."rolled_count" IS DISTINCT FROM OLD."rolled_count" OR NEW."last_roll" IS DISTINCT FROM OLD."last_roll" THEN keys := array_append(keys, 'lastRoll'); END IF;
  IF cardinality(keys) > 0 THEN
    UPDATE "tasks" SET "plan_rev" = "plan_rev" + 1, "plan_changed" = keys WHERE "id" = NEW."task_id";
  END IF;
  RETURN NULL;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "task_plan_touch" AFTER UPDATE ON "task_plan" FOR EACH ROW EXECUTE FUNCTION "task_plan_touch"()`);

        // A new, answered or edited gate changes what the ticket shows and what a move would decide.
        await queryRunner.query(`CREATE FUNCTION "task_gate_touch"() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  UPDATE "tasks" SET "gate_rev" = "gate_rev" + 1 WHERE "id" = NEW."task_id";
  RETURN NULL;
END $$`);
        // The stream's own migration touches a ticket whose gate changes (`task_touch`); where it ran, this one adds no second touch.
        if (!(await this.streamed(queryRunner))) await queryRunner.query(`CREATE TRIGGER "approvals_gate_touch" AFTER INSERT OR UPDATE ON "approvals" FOR EACH ROW EXECUTE FUNCTION "task_gate_touch"()`);

        // After tasks_seq in name order, so NEW.seq is the row's new place already.
        await queryRunner.query(`CREATE FUNCTION "task_field_seq"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE keys text[] := '{}'; k text;
BEGIN
  IF NEW."title" IS DISTINCT FROM OLD."title" THEN keys := array_append(keys, 'title'); END IF;
  IF NEW."description" IS DISTINCT FROM OLD."description" THEN keys := array_append(keys, 'description'); END IF;
  IF NEW."criteria" IS DISTINCT FROM OLD."criteria" THEN keys := array_append(keys, 'criteria'); END IF;
  IF NEW."repo_path" IS DISTINCT FROM OLD."repo_path" THEN keys := array_append(keys, 'repoPath'); END IF;
  IF NEW."repo" IS DISTINCT FROM OLD."repo" THEN keys := array_append(keys, 'repo'); END IF;
  IF NEW."state" IS DISTINCT FROM OLD."state" THEN keys := array_append(keys, 'state'); END IF;
  IF NEW."gate_rev" IS DISTINCT FROM OLD."gate_rev" THEN keys := array_append(keys, 'gate'); END IF;
  IF NEW."plan_rev" IS DISTINCT FROM OLD."plan_rev" THEN keys := keys || NEW."plan_changed"; END IF;
  NEW."plan_changed" := '{}';
  FOREACH k IN ARRAY keys LOOP
    NEW."field_seq" := NEW."field_seq" || jsonb_build_object(k, NEW."seq");
  END LOOP;
  RETURN NEW;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "tasks_zz_field_seq" BEFORE UPDATE ON "tasks" FOR EACH ROW EXECUTE FUNCTION "task_field_seq"()`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TRIGGER "tasks_zz_field_seq" ON "tasks"`);
        await queryRunner.query(`DROP FUNCTION "task_field_seq"()`);
        await queryRunner.query(`DROP TRIGGER IF EXISTS "approvals_gate_touch" ON "approvals"`);
        await queryRunner.query(`DROP FUNCTION "task_gate_touch"()`);
        await queryRunner.query(`DROP TRIGGER "tasks_plan_make" ON "tasks"`);
        await queryRunner.query(`DROP FUNCTION "task_plan_make"()`);
        await queryRunner.query(`DROP TABLE "task_plan"`);
        await queryRunner.query(`DROP FUNCTION "task_plan_touch"()`);
        await queryRunner.query(`ALTER TABLE "tasks" DROP COLUMN "gate_rev", DROP COLUMN "plan_changed", DROP COLUMN "plan_rev", DROP COLUMN "repo", DROP COLUMN "number"`);
        // `field_seq` is the stream's where its migration ran: it goes with that one.
        if (!(await this.streamed(queryRunner))) await queryRunner.query(`ALTER TABLE "tasks" DROP COLUMN "field_seq"`);
    }

    /** Whether the stream's migration of `field_seq` (AddTaskFieldSeq1795210000000) ran: both orders of merging the two leave one schema. */
    private async streamed(queryRunner: QueryRunner): Promise<boolean> {
        const [row] = (await queryRunner.query(`SELECT to_regprocedure('task_touch(uuid,text[])') IS NOT NULL AS found`)) as Array<{ found: boolean }>;
        return row!.found;
    }
}
