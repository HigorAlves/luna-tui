import { MigrationInterface, QueryRunner } from "typeorm";

/**
 * A repository's settings (what its luna.yaml held), one row per repository by its address (`github.com/owner/name`, lowercased): `values` in
 * LunaConfig's shape, `rev` for a PATCH's `If-Match`, where they came from (`imported` from the file once, `setup` from the setup gate, `person`
 * through the API, `pipeline_md` for a deprecated PIPELINE.md imported once, which does not count as a config of its own) and when the file was imported. No secret is kept here.
 *
 * The planner's project becomes one per repository: a live, unarchived project's `repo` is unique, whatever its case; an archived project and an empty `repo`
 * do not count. Where two named one repository before, the oldest keeps it and the others' `repo` is set to null (they stay, with everything else they had);
 * each project unlinked is named in the migration's log with the repository it had.
 */
export class AddProjectSettings1795900000000 implements MigrationInterface {
    name = 'AddProjectSettings1795900000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "project_settings" ("repo" text PRIMARY KEY, "values" jsonb NOT NULL DEFAULT '{}', "rev" integer NOT NULL DEFAULT 1, "source" text NOT NULL CHECK ("source" IN ('imported', 'setup', 'person', 'pipeline_md')), "imported_at" TIMESTAMP WITH TIME ZONE, "updated_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now())`);
        // A live project, as the index counts it: not deleted, not archived, with a repo.
        const live = (alias: string) => `${alias}."entity" = 'project' AND ${alias}."deleted_at" IS NULL AND ${alias}."value"->>'archived' IS DISTINCT FROM 'true' AND coalesce(${alias}."value"->>'repo', '') <> ''`;
        const answer = (await queryRunner.query(`WITH dup AS (SELECT p."id", p."value"->>'name' AS name, p."value"->>'repo' AS repo FROM "planner_items" p
              WHERE ${live("p")} AND EXISTS (
                SELECT 1 FROM "planner_items" o WHERE ${live("o")} AND lower(o."value"->>'repo') = lower(p."value"->>'repo') AND (o."created_at", o."id") < (p."created_at", p."id")))
            UPDATE "planner_items" t SET "value" = jsonb_set(t."value", '{repo}', 'null'::jsonb) FROM dup WHERE t."entity" = 'project' AND t."id" = dup."id" RETURNING dup."id", dup.name, dup.repo`)) as unknown;
        const rows = (Array.isArray(answer) && Array.isArray(answer[0]) ? answer[0] : answer) as Array<{ id: string; name: string | null; repo: string }>;
        for (const row of rows) console.log(`AddProjectSettings: project "${row.name ?? row.id}" (${row.id}) is no longer linked to ${row.repo}, which an older project has: a repository has one project`);
        await queryRunner.query(`CREATE UNIQUE INDEX "IDX_planner_items_project_repo" ON "planner_items" (lower("value"->>'repo')) WHERE ${live('"planner_items"')}`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP INDEX "IDX_planner_items_project_repo"`);
        await queryRunner.query(`DROP TABLE "project_settings"`);
    }
}
