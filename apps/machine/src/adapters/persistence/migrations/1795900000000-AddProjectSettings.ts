import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * A repository's settings (what its luna.yaml held), one row per repository by its address (`github.com/owner/name`, lowercased): `values` in
 * LunaConfig's shape, `rev` for a PATCH's `If-Match`, where they came from (`imported` from the file once, `setup` from the setup gate, `person`
 * through the API, `pipeline_md` for a deprecated PIPELINE.md imported once, which does not count as a config of its own) and when the file was imported. No secret is kept here.
 *
 * The planner's project becomes one per repository: a live project's `repo` is unique, whatever its case. Where two named one repository before,
 * the oldest keeps it and the others' `repo` is set to null (they stay, with everything else they had).
 */
export class AddProjectSettings1795900000000 implements MigrationInterface {
    name = 'AddProjectSettings1795900000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "project_settings" ("repo" text PRIMARY KEY, "values" jsonb NOT NULL DEFAULT '{}', "rev" integer NOT NULL DEFAULT 1, "source" text NOT NULL CHECK ("source" IN ('imported', 'setup', 'person', 'pipeline_md')), "imported_at" TIMESTAMP WITH TIME ZONE, "updated_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now())`);
        await queryRunner.query(`UPDATE "planner_items" p SET "value" = jsonb_set(p."value", '{repo}', 'null'::jsonb)
            WHERE p."entity" = 'project' AND p."deleted_at" IS NULL AND p."value"->>'repo' IS NOT NULL AND EXISTS (
              SELECT 1 FROM "planner_items" o WHERE o."entity" = 'project' AND o."deleted_at" IS NULL AND lower(o."value"->>'repo') = lower(p."value"->>'repo')
                AND (o."created_at", o."id") < (p."created_at", p."id"))`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_planner_items_project_repo" ON "planner_items" (lower("value"->>'repo')) WHERE "entity" = 'project' AND "deleted_at" IS NULL`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP INDEX "IDX_planner_items_project_repo"`);
        await queryRunner.query(`DROP TABLE "project_settings"`);
    }
}
