import { MigrationInterface, QueryRunner } from "typeorm";

/** RFC 0014's stream: planner entities take their numbers from `task_seq` under the tasks' own advisory
 *  lock, so one cursor covers both and commit order holds. `changes` keeps one row per entity (its last
 *  change, or its deletion); `stream_state` the database's identity and the highest number a prune removed.
 *  A planner table attaches `entity_seq_stamp('<entity>')` BEFORE INSERT OR UPDATE and AFTER DELETE: its row
 *  needs `id` and `seq bigint`; with a `field_seq jsonb` the number each column last changed at is kept too. */
export class AddStream1795200000000 implements MigrationInterface {
    name = 'AddStream1795200000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE IF NOT EXISTS "stream_state" ("only" boolean PRIMARY KEY DEFAULT true CHECK ("only"), "instance_id" uuid NOT NULL DEFAULT gen_random_uuid(), "pruned_seq" bigint NOT NULL DEFAULT 0)`);
        await queryRunner.query(`INSERT INTO "stream_state" DEFAULT VALUES ON CONFLICT DO NOTHING`);
        await queryRunner.query(`CREATE TABLE "changes" ("seq" bigint NOT NULL, "entity" text NOT NULL, "id" text NOT NULL, "op" text NOT NULL CHECK ("op" IN ('update', 'delete')), "at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now(), PRIMARY KEY ("entity", "id"))`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_changes_seq" ON "changes" ("seq")`);
        // Each column of a row that differs from before, at this number; the bookkeeping columns are never a field.
        await queryRunner.query(`CREATE FUNCTION "field_seqs"(before jsonb, after jsonb, kept jsonb, at_seq bigint) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT coalesce(kept, '{}'::jsonb) || coalesce(jsonb_object_agg(key, at_seq), '{}'::jsonb)
  FROM jsonb_each(after)
  WHERE key NOT IN ('seq', 'field_seq', 'updated_at', 'created_at') AND value IS DISTINCT FROM before -> key
$$`);
        await queryRunner.query(`CREATE FUNCTION "entity_seq_stamp"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  number bigint;
  fields jsonb;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW."seq" IS NOT DISTINCT FROM OLD."seq" AND (to_jsonb(NEW) - '{seq,field_seq,updated_at}'::text[]) = (to_jsonb(OLD) - '{seq,field_seq,updated_at}'::text[]) THEN
    RETURN NEW;
  END IF;
  PERFORM pg_advisory_xact_lock(7419400001);
  number := nextval('task_seq');
  INSERT INTO "changes" ("seq", "entity", "id", "op", "at")
    VALUES (number, TG_ARGV[0], CASE WHEN TG_OP = 'DELETE' THEN OLD."id" ELSE NEW."id" END::text, CASE WHEN TG_OP = 'DELETE' THEN 'delete' ELSE 'update' END, now())
    ON CONFLICT ("entity", "id") DO UPDATE SET "seq" = EXCLUDED."seq", "op" = EXCLUDED."op", "at" = EXCLUDED."at";
  PERFORM pg_notify('luna_stream', '{"type":"changed"}');
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  NEW."seq" := number;
  IF TG_OP = 'UPDATE' THEN
    fields := "field_seqs"(to_jsonb(OLD), to_jsonb(NEW), to_jsonb(OLD) -> 'field_seq', number);
    NEW := jsonb_populate_record(NEW, jsonb_build_object('field_seq', fields));
  END IF;
  RETURN NEW;
END $$`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP FUNCTION "entity_seq_stamp"()`);
        await queryRunner.query(`DROP FUNCTION "field_seqs"(jsonb, jsonb, jsonb, bigint)`);
        await queryRunner.query(`DROP TABLE "changes"`);
        await queryRunner.query(`DROP TABLE "stream_state"`);
    }

}
