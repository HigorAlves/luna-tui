import { MigrationInterface, QueryRunner } from "typeorm";

/** RFC 0015's concurrency rules on a ticket: `field_seq` is the number each column last changed at (`If-Match` is
 *  per field); an update that changes nothing a client sees keeps the row's number; every other one announces itself
 *  (`luna_stream`), so the stream publishes it whoever wrote it. `task_touch` stamps a row with no change of its own
 *  (a side table changed), naming the fields that did: an open gate that changes is one. */
export class AddTaskFieldSeq1795210000000 implements MigrationInterface {
    name = 'AddTaskFieldSeq1795210000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`ALTER TABLE "tasks" ADD "field_seq" jsonb NOT NULL DEFAULT '{}'::jsonb`);
        await queryRunner.query(`CREATE OR REPLACE FUNCTION "task_seq_stamp"() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  unseen text[] := '{seq,field_seq,updated_at,queued_at,idempotency_key,request_hash}';
  touched jsonb;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW."seq" IS NOT DISTINCT FROM OLD."seq" AND (to_jsonb(NEW) - unseen) = (to_jsonb(OLD) - unseen) THEN
    RETURN NEW;
  END IF;
  PERFORM pg_advisory_xact_lock(7419400001);
  PERFORM pg_notify('luna_stream', '{"type":"changed"}');
  IF TG_OP = 'DELETE' THEN
    INSERT INTO "task_tombstones" ("id", "seq", "source") VALUES (OLD."id", nextval('task_seq'), OLD."source");
    RETURN OLD;
  END IF;
  NEW."seq" := nextval('task_seq');
  IF TG_OP = 'UPDATE' THEN
    SELECT jsonb_object_agg(key, CASE WHEN value = '-1'::jsonb THEN to_jsonb(NEW."seq") ELSE value END) INTO touched FROM jsonb_each(NEW."field_seq");
    NEW."field_seq" := "field_seqs"(to_jsonb(OLD), to_jsonb(NEW), touched, NEW."seq");
  END IF;
  RETURN NEW;
END $$`);
        await queryRunner.query(`CREATE FUNCTION "task_touch"(task uuid, fields text[] DEFAULT '{}') RETURNS void LANGUAGE sql AS $$
  UPDATE "tasks" SET "seq" = -1, "field_seq" = "field_seq" || (SELECT coalesce(jsonb_object_agg(f, -1), '{}'::jsonb) FROM unnest(fields) AS f) WHERE "id" = task
$$`);
        await queryRunner.query(`CREATE FUNCTION "approval_touch"() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW."decision" IS DISTINCT FROM OLD."decision" OR NEW."requested" IS DISTINCT FROM OLD."requested" THEN
    PERFORM "task_touch"(NEW."task_id", '{gate}');
  END IF;
  RETURN NULL;
END $$`);
        await queryRunner.query(`CREATE TRIGGER "approvals_touch" AFTER INSERT OR UPDATE ON "approvals" FOR EACH ROW EXECUTE FUNCTION "approval_touch"()`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TRIGGER "approvals_touch" ON "approvals"`);
        await queryRunner.query(`DROP FUNCTION "approval_touch"()`);
        await queryRunner.query(`DROP FUNCTION "task_touch"(uuid, text[])`);
        await queryRunner.query(`CREATE OR REPLACE FUNCTION "task_seq_stamp"() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(7419400001);
  IF TG_OP = 'DELETE' THEN
    INSERT INTO "task_tombstones" ("id", "seq", "source") VALUES (OLD."id", nextval('task_seq'), OLD."source");
    RETURN OLD;
  END IF;
  NEW."seq" := nextval('task_seq');
  RETURN NEW;
END $$`);
        await queryRunner.query(`ALTER TABLE "tasks" DROP COLUMN "field_seq"`);
    }

}
