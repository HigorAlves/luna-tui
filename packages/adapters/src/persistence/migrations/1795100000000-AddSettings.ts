import { MigrationInterface, QueryRunner } from "typeorm";

/** One row per settings area: `rev` is what a PATCH's `If-Match` names, `enabled` the switch of the area's loops and automatic
 *  writes: null while nobody has decided it, though its values may be written. No secret is
 *  kept here: credentials are files (packages/adapters/src/settings/credential-files.ts). */
export class AddSettings1795100000000 implements MigrationInterface {
    name = 'AddSettings1795100000000'

    public async up(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`CREATE TABLE "settings" ("area" text PRIMARY KEY, "rev" integer NOT NULL DEFAULT 1, "enabled" boolean, "values" jsonb NOT NULL DEFAULT '{}', "updated_at" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now())`);
    }

    public async down(queryRunner: QueryRunner): Promise<void> {
        await queryRunner.query(`DROP TABLE "settings"`);
    }

}
